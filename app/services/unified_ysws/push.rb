require "zlib"

module UnifiedYsws
  # Pushes approved ships to Battletown's own YSWS submission base (feature flag `unified_airtable`), the way Save Point does: one new row per
  # approved ship in a "YSWS Project Submission" table with Save Point's field set (UnifiedYsws::Row; docs/unified-airtable-setup.md), created
  # with "Automation - Submit to Unified YSWS" ticked only when `tick_submit` is on and the row is complete (otherwise unticked, and a person ticks it
  # in Airtable). That base's automation (owned by the Unified YSWS admins) then copies the row into the Unified YSWS Projects DB. Battletown never writes to the Unified base: it only READS its Approved Projects table, as Save
  # Point does, to write the duplicate justification. That search is UnifiedYsws::DoubleClaim's (one request: code URL, playable link or the player's
  # email), so a record that could hold this ship's time (a possible double claim) is seen here too: with the reviewer's typed `double_claim` reason on
  # the ship its facts and that reason go in the duplicate justification; without one the row is NOT sent but parked for a person (`possible_double_claim`).
  #
  # CREATE ONLY. Airtable::Client has no other write, and a row is never changed after it is created: so a row is sent only when it is complete
  # (unless the owner sets `allow_incomplete`), and the ship waits until it is. What a row needs and where it comes from:
  #   - the player's name, email, birthday and address: Hack Club Auth, read at push time with the sign-in token they left (UnifiedYsws::Sources).
  #     NEVER stored here, logged, put in a job's arguments or an error; they exist only in the request to Airtable. No usable token, or a detail
  #     missing there: the row waits for a sign-in (`awaiting_signin`, tried daily and as soon as they sign in; a person looks after N days).
  #   - the screenshot: a one-hour signed link to the ship's first picture in R2 (no picture, or one still in Postgres: a person looks).
  #
  # How it runs. Approving a ship only leaves an outbox row (UnifiedAirtablePush; `enqueue`, called by UnifiedYsws::Triggers after the approval
  # has committed) and nudges UnifiedYsws::PushJob; the rake task `unified:push` (cron, every 5 minutes) is the backstop. While any id in the
  # `unified_submissions:` config is blank (the base is not made yet) a run does nothing but say not_configured. A run takes due ships one at a
  # time, at most one Airtable request a second, and ends early on anything that says "stop": a rate limit, a bad token, a refused request (any
  # 4xx from a lookup or a create halts the run: the table or the formula is not what we think), a dead network, Hack Club Auth down.
  #
  # Never a second row. Once a create has been sent for a ship (`create_attempted_at`, never cleared), EVERY later try of it begins with the exact
  # lookup (read only) by "Battletown Ship ID", or when that column is unmapped by the reference sentence at the end of Additional Justification: one row found is adopted, none means create, two go to a person. That holds after a timeout or a
  # 5xx (the row also waits `settle_seconds`), and after a person presses "try again" on the admin page. A lookup that keeps failing goes to a person.
  #
  # One bad ship never blocks the queue. A request Airtable refuses as a whole (any 4xx) halts the run and shows on the admin page, and that ship
  # moves to the back. When the same ship is refused `quarantine_after` runs in a row while other ships went through meanwhile, it goes to a person
  # (refused_422). When every ship is refused (the table changed), nothing is set aside and every run halts until the config is fixed.
  #
  # With no token the run does nothing and says so (`health`): rows stay pending. It never raises into an approval.
  class Push
    HEALTH_KEY = "unified_airtable:health".freeze
    LOCK_KEY = Zlib.crc32("unified_airtable_push")
    HALT_REASONS = %w[unauthorized schema_drift invalid_request not_found no_token not_configured screenshot_store].freeze
    COOLDOWN_REASONS = %w[schema_drift invalid_request not_found].freeze
    HALT_ALERT_EVERY = 1.hour
    NUDGE_DELAY = 10.seconds
    HCA_RETRY = 15.minutes
    HALT_CODES = { unauthorized: "unauthorized", not_found: "not_found", no_token: nil }.freeze
    TALLIES = %i[pushed adopted failed skipped needs_review awaiting_signin awaiting_eligibility released requests halted idle].freeze

    Health = Data.define(:reason, :since) # reason: one of HALT_REASONS, as a symbol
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

      # A player signed in (their Hack Club Auth token is fresh): their ships waiting for a sign-in are due now. Never raises into the sign-in.
      def signed_in(user)
        return unless user && enabled?

        due = UnifiedAirtablePush.where(status: "awaiting_signin", ship_id: Ship.where(user_id: user.id).select(:id))
                                 .update_all(next_attempt_at: Time.current, updated_at: Time.current)
        UnifiedYsws::PushJob.set(wait: NUDGE_DELAY).perform_later if due.positive?
        nil
      rescue StandardError => error
        Rails.logger.warn("unified.airtable sign-in nudge failed (#{error.class})")
        nil
      end

      # A player's verification or eligibility changed (User saves it from Hack Club Auth at sign-in, or staff edit it): if they now count, their
      # ships held back for it are due now. Never raises into the save.
      def eligibility_changed(user)
        return unless user && enabled? && eligible?(user)

        due = UnifiedAirtablePush.where(status: "awaiting_eligibility", ship_id: Ship.where(user_id: user.id).select(:id))
                                 .update_all(next_attempt_at: Time.current, updated_at: Time.current)
        UnifiedYsws::PushJob.set(wait: NUDGE_DELAY).perform_later if due.positive?
        nil
      rescue StandardError => error
        Rails.logger.warn("unified.airtable eligibility nudge failed (#{error.class})")
        nil
      end

      # Unified YSWS takes only people who are verified with Hack Club AND YSWS eligible, whatever the shop's `eligibility_gate` flag says.
      def eligible?(user) = hold_code(user).nil?

      # Why this player's ships are held back, or nil when they can go.
      def hold_code(user)
        return "not_verified" unless user.verification_verified?

        "not_eligible" unless user.ysws_eligible?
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

      # Puts every failed ship back in the queue (a person decided it is worth another go). Returns how many.
      def retry_failed(now: Time.current)
        UnifiedAirtablePush.where(status: "failed").update_all(status: "pending", attempts: 0, refusals: 0, first_refused_at: nil, next_attempt_at: now,
                                                               in_flight_at: nil, last_error_code: nil, updated_at: now)
      end

      # Counts by status, plus how many waiting rows are maybe-created, for the admin page. No person, no text.
      def counts
        UnifiedAirtablePush.counts.symbolize_keys.merge(in_flight: UnifiedAirtablePush.in_flight.count)
      end

      # Why the push is not working right now, or nil. The config and token checks are live; the other reasons are the last halt, which the next
      # successful request clears.
      def health
        if enabled?
          return Health.new(reason: :not_configured, since: nil) unless Airtable::SubmissionConfig.current.configured?
          return Health.new(reason: :no_token, since: nil) unless Airtable::Client.token?
        end

        halt = read_halt
        halt && !%w[no_token not_configured].include?(halt[:reason]) ? Health.new(reason: halt[:reason].to_sym, since: halt[:since]) : nil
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

    def initialize(client: nil, lookup_client: nil, config: Airtable::SubmissionConfig.current, lookup_config: Airtable::UnifiedLookupConfig.current,
                   now: nil, hca_http: nil)
      @config = config
      @lookup_config = lookup_config
      @client = client
      @lookup_client = lookup_client
      @fixed_now = now
      @hca_http = hca_http
      @tally = TALLIES.index_with(0)
      @stop = false
      @handled = 0
    end

    def run
      return idle!(nil) unless self.class.enabled?
      return not_configured! unless @config.configured?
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

    def lookup_client = @lookup_client ||= Airtable::Client.new(config: @lookup_config)

    def hca_http = @hca_http ||= Hca::Http.new

    # The base is not made yet (or an id is missing): nothing is read or sent, rows wait, and the monitor goes red.
    def not_configured!
      @tally[:halted] = 1
      self.class.write_halt(:not_configured, config_digest, now) # the one log line is idle!'s
      idle!(:not_configured)
    end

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
        push = UnifiedAirtablePush.due(now).order(:next_attempt_at, :id).includes(ship: [ :project, { user: :hackatime_connection } ]).first
        break unless push

        @handled += 1
        deliver(push)
      end
    end

    def deliver(push)
      ship = push.ship
      return skip(push, "not_approved") unless ship.status_approved?
      return skip(push, "excluded_player") if ship.user.analytics_excluded?
      # Belt and braces: a ship whose window holds a staff member's simulated time (StaffSimulation) is never sent, whatever else let it through
      # (Ships::Submit already refuses to send one for review). A person looks.
      return review(push, push.attempts, "simulated_time") if simulated?(ship)
      return review(push, push.attempts, "no_playable_url") if ship.snapshot_value(:demo_url).blank? && !@config.allow_incomplete

      held = self.class.hold_code(ship.user)
      return hold(push, held) if held

      # Eligible now: a ship that was held for it is an ordinary waiting one again.
      push.update!(status: "pending", awaiting_since: nil, last_error_code: nil) if push.status == "awaiting_eligibility"

      screenshot_key = source(push) { Sources.screenshot_key(ship) } or return
      return if push.create_attempted? && adopted?(push, ship)

      identity = source(push) { Sources.identity(ship.user, http: hca_http, now: now) } or return
      return unless identity_ok?(push, identity)

      lookup = look_up(push, ship, identity.email) or return
      return review(push, push.attempts, "possible_double_claim") if lookup.possible.any? && ship.approval_overrides.to_h["double_claim"].to_s.squish.empty?

      url = source(push) { Sources.screenshot_url(screenshot_key, @config.screenshot_url_ttl) } or return
      fields = build(push, ship, identity, url, lookup) or return
      create(push, fields)
    end

    # The NET simulated time per date, as StaffSimulation counts it everywhere: a reset writes negative rows with the same tag (nothing is deleted), so
    # a day that was simulated and then reset nets to zero and does not count; a former staff member's real ship from such days is sent normally.
    def simulated?(ship) = StaffSimulation.simulated_on?(ship.user, ship.window_start_date..ship.window_end_date)

    # Runs a source; a Problem becomes the row's status (a sign-in, a person, a later try or a halt) and nil is returned.
    def source(push)
      yield
    rescue Sources::Problem => problem
      case problem.kind
      when :signin then awaiting(push, problem.code)
      when :review then review(push, push.attempts, problem.code)
      when :store
        push.update!(last_error_code: problem.code)
        @tally[:released] += 1
        halt!(:screenshot_store)
      else
        push.update!(last_error_code: problem.code, next_attempt_at: now + HCA_RETRY)
        @tally[:released] += 1
        @stop = true # Hack Club Auth or R2 is having trouble: the next ship would meet the same wall
      end
      nil
    end

    # The player's details are all there (or the owner lets an incomplete row through). An email that is missing or not an email always goes to a
    # person: a row is never sent without one. Anything else missing waits for a sign-in (the player may add it to Hack Club Auth meanwhile).
    def identity_ok?(push, identity)
      if identity.email.blank?
        review(push, push.attempts, "no_email")
        return false
      end
      missing = Row.missing(push.ship, identity, "present") - %w[no_email no_playable_url no_screenshot]
      if missing.any? && !@config.allow_incomplete
        awaiting(push, missing.first)
        return false
      end
      push.update!(status: "pending", awaiting_since: nil) if push.status == "awaiting_signin"
      true
    end

    # Before any create for a ship a create was ever sent for: the exact lookup in our own base (by "Battletown Ship ID" when mapped, else by the reference sentence in Additional Justification). One row: adopt it. None: go on
    # to create. Two or more: a duplicate already exists, a person sorts it out. True when the row was settled (or the lookup failed).
    def adopted?(push, ship)
      @tally[:requests] += 1
      ids = if @config.field(:ship_id).present?
        client.find_by_field_value(:ship_id, Row.key(ship))
      else
        client.find_by_text(:justification_additional, Row.marker(ship))
      end
      self.class.clear_halt
      case ids.size
      when 0
        push.update!(in_flight_at: nil)
        false
      when 1
        push.update!(status: "pushed", airtable_record_id: ids.first, pushed_at: now, in_flight_at: nil, awaiting_since: nil, refusals: 0,
                     first_refused_at: nil, last_error_code: nil)
        @tally[:adopted] += 1
        true
      else
        review(push, push.attempts, "duplicate_rows")
        true
      end
    rescue ActiveRecord::RecordNotUnique
      review(push, push.attempts, "duplicate_rows")
      true
    rescue Airtable::Error => error
      refused(push, error, create: false)
      true
    end

    # The read-only search of the Unified YSWS DB for the ship's code URL, playable link and the player's email (UnifiedYsws::DoubleClaim.lookup: one
    # request). Nil (and the row handled) when it failed: nothing is sent without it, as Save Point waits rather than send a row whose duplicate
    # justification it could not write.
    def look_up(push, ship, email)
      @tally[:requests] += 1
      lookup = DoubleClaim.lookup(ship, email: email, client: lookup_client, config: @lookup_config)
      self.class.clear_halt
      lookup
    rescue Airtable::Error => error
      refused(push, error, create: false)
      nil
    end

    def build(push, ship, identity, url, lookup)
      Row.fields(ship, identity: identity, screenshot_url: url, lookup: lookup, config: @config)
    rescue StandardError => error
      Rails.logger.warn("unified.airtable could not build a row (#{error.class})")
      fail!(push, "build_failed")
      nil
    end

    def create(push, fields)
      # Committed before the request goes out: if this process dies mid-request, the mark tells the next run the row may exist.
      push.update!(in_flight_at: now, create_attempted_at: push.create_attempted_at || now)
      @tally[:requests] += 1
      record_id = client.create_records([ fields ]).first
      push.update!(status: "pushed", airtable_record_id: record_id, pushed_at: now, in_flight_at: nil, awaiting_since: nil, refusals: 0,
                   first_refused_at: nil, last_error_code: nil)
      @tally[:pushed] += 1
      self.class.clear_halt
    rescue Airtable::Error => error
      refused(push, error, create: true)
    end

    # `create`: this was the create request, so any answer that says nothing was created clears the in-flight mark; after a failed lookup the mark
    # stays as it was (an earlier create may have landed).
    def refused(push, error, create:)
      flight = create ? nil : push.in_flight_at
      case error
      when Airtable::Error::RateLimited then slow_down(push, error, flight)
      when Airtable::Error::Unauthorized then stop_for(push, :unauthorized, flight)
      when Airtable::Error::NotFound then stop_for(push, :not_found, flight)
      when Airtable::Error::NoToken then stop_for(push, :no_token, flight)
      when Airtable::Error::InvalidRequest then refused_request(push, error, flight)
      else create && error.ambiguous? ? maybe_created(push, error) : not_created(push, error, flight)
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

    # Airtable refused the request as a whole (a 4xx: an unknown field, a value or a formula it will not take) and created nothing. The run halts
    # and the admin page says so, every time. The ship moves to the back of the queue, so the next run starts with others; after `quarantine_after`
    # refusals in a row, if other ships went through since the first one (so it is this ship, not the table), it goes to a person.
    def refused_request(push, error, flight)
      refusals = [ push.refusals + 1, 100 ].min
      first = push.first_refused_at || now
      reason = error.status == 422 ? "refused_422" : "refused_4xx"
      if refusals >= @config.quarantine_after && others_went_through_since?(push, first)
        push.update!(refusals: refusals, first_refused_at: first)
        review(push, push.attempts, reason)
      else
        push.update!(in_flight_at: flight, last_error_code: error.code, refusals: refusals, first_refused_at: first, next_attempt_at: now + backoff(refusals))
        @tally[:released] += 1
      end
      halt!(error.status == 422 ? :schema_drift : :invalid_request)
    end

    def others_went_through_since?(push, time) = UnifiedAirtablePush.where(status: "pushed", pushed_at: time..).where.not(id: push.id).exists?

    # Nothing was created by this request (we never connected, or it was a lookup): back off and stop the run, since the next ship would meet the
    # same wall. After too many tries a row that may have landed earlier goes to a person, one that surely did not is failed.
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

    # The create may have landed. The row keeps its in-flight mark and waits at least `settle_seconds` before the exact lookup that comes first next time.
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

    # The player has to sign in again (or add a detail to Hack Club Auth). Tried again daily, and at once when they sign in; a person looks after
    # `awaiting_signin_max_days`.
    def awaiting(push, code)
      since = push.awaiting_since || now
      return review(push, push.attempts, "signin_expired") if since <= now - @config.awaiting_signin_max_days.days

      push.update!(status: "awaiting_signin", awaiting_since: since, in_flight_at: nil, next_attempt_at: now + @config.awaiting_signin_retry_hours.hours,
                   last_error_code: code)
      @tally[:awaiting_signin] += 1
    end

    # Approved, but the player is not verified or not YSWS eligible (as last read from Hack Club Auth at sign-in): nothing is read or sent. Checked
    # again daily, and at once when their state changes (`eligibility_changed`). It never expires and never goes to a person: it just waits.
    def hold(push, code)
      push.update!(status: "awaiting_eligibility", awaiting_since: push.awaiting_since || now, in_flight_at: push.in_flight_at, last_error_code: code,
                   next_attempt_at: now + @config.awaiting_signin_retry_hours.hours)
      @tally[:awaiting_eligibility] += 1
    end

    def fail!(push, code, attempts: push.attempts + 1)
      push.update!(status: "failed", attempts: [ attempts, UnifiedAirtablePush::MAX_ATTEMPTS ].min, in_flight_at: nil, last_error_code: code)
      @tally[:failed] += 1
    end

    def review(push, attempts, code)
      push.update!(status: "needs_review", attempts: [ attempts, UnifiedAirtablePush::MAX_ATTEMPTS ].min, in_flight_at: nil, awaiting_since: nil,
                   last_error_code: code)
      @tally[:needs_review] += 1
    end

    def skip(push, code)
      push.update!(status: "skipped", in_flight_at: nil, awaiting_since: nil, last_error_code: code)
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

    def config_digest = Digest::SHA256.hexdigest([ @config.to_h, @lookup_config.to_h ].inspect).first(12)
  end
end
