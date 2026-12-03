require "zlib"

module UnifiedYsws
  # Pushes approved ships to the "Approved Projects" table of the Unified YSWS Projects DB in Airtable (feature flag `unified_airtable`), one new
  # row per approved ship, filled the way Save Point's rows are (UnifiedYsws::Row).
  #
  # CREATE ONLY. The base is shared with other programs and is not ours to change, so the only write ever sent is a new row (Airtable::Client
  # has no other write; test/services/airtable/create_only_test.rb keeps it that way). No update, upsert, delete or schema call, no field added:
  # the rows use fields that already exist (config/airtable.yml, `unified:`). A row is never changed after it is created, even when the ship
  # changes; a later approved ship of the same project is a new row that claims only its own hours.
  #
  # How it runs. Approving a ship only leaves an outbox row (UnifiedAirtablePush; `enqueue`, called by UnifiedYsws::Triggers after the approval
  # has committed) and nudges UnifiedYsws::PushJob; the rake task `unified:push` (cron, every 5 minutes) is the backstop. A run takes due ships one
  # at a time: first a read-only lookup of the rows that already carry the ship's code URL (for the duplicate justification, as Save Point does,
  # and to find this ship's own row if an earlier create landed), then the create. At most one request a second (the NPS push uses the other
  # four of the base's five), and the run ends early on anything that says "stop": a rate limit, a bad token, a changed table, a dead network.
  #
  # Never a second row. A create that timed out or got a 5xx may still have landed, so the outbox row keeps `in_flight_at`, waits
  # `settle_seconds`, and is looked up again before anything is created: a row of ours with the same code URL, email, approval date and hours
  # is adopted. If the lookup keeps failing the row becomes `needs_review` and a person settles it. A failure that cannot have created anything
  # (refused, no connection, a 4xx) is simply retried later.
  #
  # With no token the run does nothing and says so (`health`): rows stay pending. It never raises into an approval.
  class Push
    HEALTH_KEY = "unified_airtable:health".freeze
    LOCK_KEY = Zlib.crc32("unified_airtable_push")
    HALT_REASONS = %w[unauthorized schema_drift not_found no_token].freeze
    COOLDOWN_REASONS = %w[schema_drift not_found].freeze
    HALT_ALERT_EVERY = 1.hour
    NUDGE_DELAY = 10.seconds
    HALT_CODES = { unauthorized: "unauthorized", not_found: "not_found", no_token: nil }.freeze
    TALLIES = %i[pushed adopted failed skipped needs_review released requests halted idle].freeze

    Health = Data.define(:reason, :since) # reason: no_token, unauthorized, schema_drift or not_found (symbols)
    Backfill = Data.define(:applied, :to_create, :created, :excluded)

    class << self
      def enabled? = Features.enabled?(:unified_airtable)

      def run(**) = new(**).run

      # Called after a ship's approval has committed (UnifiedYsws::Triggers). Writes the outbox row for an approved ship of a player who counts
      # (never staff, simulated players or listed testers) while the flag is on, and nudges the job. Never raises: a failure here must not touch
      # the approval that was just saved, and `backfill` picks up any ship that was missed. Safe to call twice for one ship (one row per ship).
      def enqueue(ship)
        return unless enabled? && ship&.status_approved? && !ship.user.analytics_excluded?

        UnifiedAirtablePush.create_or_find_by!(ship_id: ship.id)
        UnifiedYsws::PushJob.set(wait: NUDGE_DELAY).perform_later
        nil
      rescue StandardError => error
        Rails.logger.warn("unified.airtable enqueue failed (#{error.class})")
        nil
      end

      # Outbox rows for approved ships that have none (approved before the push existed, or while the flag was off). A dry run unless `apply`:
      # it counts and writes nothing. Safe to repeat (one outbox row per ship).
      def backfill(apply: false, since: nil)
        scope = Ship.where(status: "approved").where.not(id: UnifiedAirtablePush.select(:ship_id))
        scope = scope.where(reviewed_at: since..) if since
        included = scope.joins(:user).merge(User.analytics_included)
        to_create = included.count
        excluded = scope.count - to_create
        return Backfill.new(applied: false, to_create: to_create, created: 0, excluded: excluded) unless apply

        created = 0
        included.order(:reviewed_at, :id).each do |ship|
          created += 1 if UnifiedAirtablePush.create_or_find_by!(ship_id: ship.id).previously_new_record?
        end
        Backfill.new(applied: true, to_create: to_create, created: created, excluded: excluded)
      end

      # Puts every refused ship back in the queue (a person decided it is worth another go). Returns how many.
      def retry_failed(now: Time.current)
        UnifiedAirtablePush.where(status: "failed").update_all(status: "pending", attempts: 0, next_attempt_at: now, in_flight_at: nil,
                                                               last_error_code: nil, updated_at: now)
      end

      # Counts by status, plus how many pending rows are maybe-created, for the admin page. No person, no text.
      def counts
        UnifiedAirtablePush.counts.symbolize_keys.merge(in_flight: UnifiedAirtablePush.in_flight.count)
      end

      # Why the push is not working right now, or nil when it is (or has nothing to do). The token check is live; the other reasons are the last
      # halt, which the next successful request clears.
      def health
        return Health.new(reason: :no_token, since: nil) if enabled? && !Airtable::Client.token?

        halt = read_halt
        halt && halt[:reason] != "no_token" ? Health.new(reason: halt[:reason].to_sym, since: halt[:since]) : nil
      end

      def read_halt
        halt = Rails.cache.read(HEALTH_KEY)
        halt.is_a?(Hash) && HALT_REASONS.include?(halt[:reason].to_s) ? halt : nil
      end

      # Remembers that the push is halted (since when, when it last tried, when it was last announced). True when worth a log line.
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

    def initialize(client: nil, config: Airtable::UnifiedConfig.current, now: nil, app_url: ENV["APP_URL"])
      @config = config
      @client = client
      @fixed_now = now
      @app_url = app_url
      @tally = TALLIES.index_with(0)
      @stop = false
      @handled = 0
    end

    def run
      return idle!(nil) unless self.class.enabled?
      return no_token! unless Airtable::Client.token?
      return cool_down! if cooling_down?

      with_lock { drain } || idle!(:locked)
      log_run
      @tally
    rescue StandardError => error
      Rails.logger.warn("unified.airtable run stopped (#{error.class})")
      raise
    end

    private

    def now = @fixed_now || Time.current

    def client = @client ||= Airtable::Client.new(config: @config)

    def no_token!
      idle!(:no_token)
      halt!(:no_token)
    end

    def cool_down!
      @tally[:halted] = 1
      idle!(:cooldown)
    end

    def idle!(reason)
      @tally[:idle] = 1
      Rails.logger.info("unified.airtable idle reason=#{reason}") if reason
      @tally
    end

    # Counts only: never a ship, a person, a URL or an error message.
    def log_run
      Rails.logger.info("unified.airtable run #{@tally.map { |name, count| "#{name}=#{count}" }.join(' ')}") if @tally.values.any?(&:positive?)
      Rails.logger.info("unified.airtable mapping_gap=#{@config.gaps.join(',')}") if @config.gaps.any?
    end

    # One run at a time, across processes (the cron task and the nudged job): a session advisory lock on the database.
    def with_lock
      UnifiedAirtablePush.connection_pool.with_connection do |connection|
        return false unless connection.select_value("SELECT pg_try_advisory_lock(#{LOCK_KEY})")

        begin
          yield
        ensure
          connection.execute("SELECT pg_advisory_unlock(#{LOCK_KEY})")
        end
        true
      end
    end

    # Every path through `deliver` either settles the row, moves its next attempt into the future, or stops the run, so this cannot spin.
    def drain
      until @stop || @handled >= @config.run_cap
        push = UnifiedAirtablePush.due(now).order(:id).includes(ship: [ :project, { user: :hackatime_connection } ]).first
        break unless push

        @handled += 1
        deliver(push)
      end
    end

    def deliver(push)
      ship = push.ship
      return skip(push, "not_approved") unless ship.status_approved?
      return skip(push, "excluded_player") if ship.user.analytics_excluded?

      lookup = look_up(push, ship) or return
      if (record_id = lookup.own_record_id)
        push.update!(status: "pushed", airtable_record_id: record_id, pushed_at: now, in_flight_at: nil, last_error_code: nil)
        @tally[:adopted] += 1
        return
      end
      fields = build(push, ship, lookup) or return
      create(push, fields)
    end

    # The read-only lookup of the ship's code URL. Nil (and the row handled) when it failed: nothing is created without it, as Save Point waits
    # rather than send a row whose duplicate justification it could not write.
    def look_up(push, ship)
      key = CodeUrl.key(ship.repo_url)
      records = []
      if key
        @tally[:requests] += 1
        records = client.find_by_code_url(key)
        self.class.clear_halt
      end
      Lookup.new(records, ship: ship, key: key, config: @config)
    rescue Airtable::Error => error
      refused(push, error, created_maybe: false, clears_flight: false)
      nil
    end

    def build(push, ship, lookup)
      Row.fields(ship, lookup: lookup, config: @config, app_url: @app_url)
    rescue StandardError => error
      Rails.logger.warn("unified.airtable could not build a row (#{error.class})")
      fail!(push, "build_failed")
      nil
    end

    def create(push, fields)
      # Committed before the request goes out: if this process dies mid-request, the mark tells the next run the row may exist.
      push.update!(in_flight_at: now)
      @tally[:requests] += 1
      record_id = client.create_records([ fields ]).first
      push.update!(status: "pushed", airtable_record_id: record_id, pushed_at: now, in_flight_at: nil, last_error_code: nil)
      @tally[:pushed] += 1
      self.class.clear_halt
    rescue Airtable::Error => error
      refused(push, error, created_maybe: error.ambiguous?, clears_flight: true)
    end

    # `created_maybe`: the request may have landed (a create that timed out or got a 5xx). `clears_flight`: this was the create, so any answer
    # that says nothing was created clears the in-flight mark; after a failed lookup the mark stays as it was (an earlier create may have landed).
    def refused(push, error, created_maybe:, clears_flight:)
      flight = clears_flight ? nil : push.in_flight_at
      case error
      when Airtable::Error::RateLimited then slow_down(push, error, flight)
      when Airtable::Error::Unauthorized then stop_for(push, :unauthorized, flight)
      when Airtable::Error::NotFound then stop_for(push, :not_found, flight)
      when Airtable::Error::NoToken then stop_for(push, :no_token, flight)
      when Airtable::Error::InvalidRequest then invalid(push, error, flight)
      else created_maybe ? maybe_created(push, error) : not_created(push, error, flight)
      end
    end

    def slow_down(push, error, flight)
      push.update!(in_flight_at: flight, last_error_code: "rate_limited", next_attempt_at: now + (error.retry_after || @config.default_retry_after))
      @tally[:released] += 1
      @stop = true
    end

    def stop_for(push, reason, flight)
      push.update!(in_flight_at: flight, last_error_code: HALT_CODES[reason] || push.last_error_code)
      @tally[:released] += 1
      halt!(reason)
    end

    # Airtable refused the request as a whole and created nothing. An unknown field means the table changed under us: stop, keep the row. Anything
    # else is this one ship (a value it will not take): it waits for a person.
    def invalid(push, error, flight)
      if error.unknown_field?
        push.update!(in_flight_at: flight, last_error_code: "unknown_field")
        @tally[:released] += 1
        halt!(:schema_drift)
      elsif flight
        # The lookup was refused while an earlier create may have landed: only a person can tell now.
        review(push, push.attempts + 1, "ambiguous_no_lookup")
      else
        fail!(push, error.code)
      end
    end

    # Nothing was created by this request (we never connected, or it was the lookup): back off and stop the run, since the next ship would meet
    # the same wall. After too many tries a row that may have landed earlier goes to a person, one that surely did not is refused.
    def not_created(push, error, flight)
      attempts = push.attempts + 1
      if attempts >= @config.max_attempts
        flight ? review(push, attempts, "ambiguous_no_lookup") : fail!(push, "exhausted", attempts: attempts)
      else
        push.update!(attempts: attempts, in_flight_at: flight, next_attempt_at: now + backoff(attempts), last_error_code: error.code)
        @tally[:released] += 1
      end
      @stop = true
    end

    # The create may have landed. The row keeps its in-flight mark and waits at least `settle_seconds` before the lookup that comes first next time.
    def maybe_created(push, error)
      attempts = push.attempts + 1
      if attempts >= @config.max_attempts
        review(push, attempts, "exhausted")
      else
        push.update!(attempts: attempts, next_attempt_at: now + [ backoff(attempts), @config.settle_seconds.seconds ].max, last_error_code: error.code)
        @tally[:released] += 1
      end
      @stop = true
    end

    def fail!(push, code, attempts: push.attempts + 1)
      push.update!(status: "failed", attempts: [ attempts, UnifiedAirtablePush::MAX_ATTEMPTS ].min, in_flight_at: nil, last_error_code: code)
      @tally[:failed] += 1
    end

    def review(push, attempts, code)
      push.update!(status: "needs_review", attempts: [ attempts, UnifiedAirtablePush::MAX_ATTEMPTS ].min, in_flight_at: nil, last_error_code: code)
      @tally[:needs_review] += 1
    end

    def skip(push, code)
      push.update!(status: "skipped", in_flight_at: nil, last_error_code: code)
      @tally[:skipped] += 1
    end

    def backoff(attempts) = [ 2**attempts, @config.backoff_cap_minutes ].min.minutes

    def halt!(reason)
      @tally[:halted] = 1
      @stop = true
      Rails.logger.warn("unified.airtable halted reason=#{reason}") if self.class.write_halt(reason, config_digest, now)
      @tally
    end

    def cooling_down?
      halt = self.class.read_halt
      halt && COOLDOWN_REASONS.include?(halt[:reason]) && halt[:digest] == config_digest && halt[:at] > now - @config.halt_cooldown_minutes.minutes
    end

    def config_digest = Digest::SHA256.hexdigest(@config.to_h.to_a.inspect).first(12)
  end
end
