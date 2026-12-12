require "zlib"

module Loops
  # Keeps one row per player current in the Loops users table of Battletown's Airtable base (feature flag `loops_sync`), the way Stardance feeds
  # Loops: Battletown never calls Loops. Hack Club's email-tools polls the base and turns each `Loops - <name>` column into a value on the Loops
  # contact with that Email, or, for a timestamp column, an event (docs/loops-sync.md, handbook: Loops - Airtable Integration). What a row carries (Airtable::LoopsConfig): the player's email (the key), their first and last name
  # (from Hack Club Auth, in two plain columns that a formula column joins for email-tools), the name of their current (active) project, when they last sent a ship in, when they last signed in, and the project they have coded
  # the most on that is not on any ship yet, with those hours (Ships::Window, the figure the ship page and the reminder DMs use), and when Hackatime time
  # FIRST arrived on a project they linked (blank for someone who has never coded on one: in Loops, "has not done the event"). Times are
  # timestamps, not "shipped today" booleans, as the handbook and email-tools ask: a segment on "within the last day" never goes stale, a boolean would
  # until the next sync. Whether a timestamp that changes again fires a NEW event in Loops is not documented: check it on one contact before relying on it.
  #
  # Who: players with an email, who have not switched email off (`email_opted_out_at`, the Settings switch that exists while the `email` flag is on)
  # and are not staff or test players (User.analytics_included: the stored flag and the live lists). Someone who switches email off after being sent
  # stops being updated; removing their contact is for Loops (the unsubscribe link there). Nothing here deletes: Airtable::Client has no delete.
  #
  # How it runs. `rake loops:sync` (cron, every 5 minutes; the cron job exists once the flag is on) sends players who are due: `loops_synced_at` is NULL
  # (a sign-in, a ship, a new active project, a new name or email, or never sent) or older than `refresh_hours` (the backstop for a change no hook
  # saw). Due ones go oldest first, `batch_size` to a request, at most `run_cap` a run, paced to the base's limit (Airtable::Pacer). The run is
  # idempotent (an upsert on Email), so there is no outbox and no "maybe it landed": a timeout is simply tried again next run.
  #
  # A batch is CLAIMED, and only then read: its players' `loops_synced_at` is set to the run's time, and the rows are built from what is read after
  # that. A change before the claim is in what is read; a change after it nulls the stamp again, so the next pass sends it. Either way it is not lost.
  # A run that stops early gives the claim back (only for rows still carrying its stamp).
  #
  # One row per email. Two players can share an email (nothing makes it unique), and Airtable refuses the same key twice in a request, so every due
  # player's namesakes are claimed and read with them and the one who signed in last speaks for the email.
  #
  # Anything that says "stop" ends the run (halted, and the rake task exits non-zero): no token, a refused token, a missing table, a changed field, a
  # rate limit, a dead network, Airtable down. A batch Airtable refuses as a whole for a value is sent again one player at a time, and a player it
  # still refuses is left for the next refresh (failed) so one bad row never blocks the rest. But REFUSAL_STREAK refusals in a row, with nothing taken
  # in between, mean the table is wrong (a column of the wrong type, say) and not the players: that stops the run too, so it is loud. Counts only
  # are logged: never an email, name or project.
  class UserSync
    LOCK_KEY = Zlib.crc32("loops_user_sync")
    TALLIES = %i[sent duplicates failed requests halted not_configured].freeze
    # A refusal that means the table is not what we think: stop, do not retry row by row.
    STOP_REFUSALS = %w[unknown_field].freeze
    REFUSAL_STREAK = 5

    class << self
      def enabled? = Features.enabled?(:loops_sync)

      def run(**) = new(**).run
    end

    def initialize(config: Airtable::LoopsConfig.current, client: nil, now: Time.current)
      @config = config
      @client = client
      @now = now.change(usec: now.usec) # the column keeps microseconds: a claim must compare equal to what it wrote
      @tally = TALLIES.index_with(0)
      @stop = false
      @refused = 0 # refusals in a row
    end

    # Returns the counts (TALLIES). Does nothing, and says so with all zeros, while the flag is off; with the flag on but the table not set up or no
    # token it counts one halt, so the scheduled run goes red instead of looking healthy.
    def run
      return @tally unless self.class.enabled?
      return halt!(:not_configured) unless @config.configured?
      return halt!(nil) unless @client || Airtable::Client.token?

      with_lock { drain }
      log_run
      @tally
    rescue StandardError => error
      Rails.logger.warn("loops.sync run failed (#{error.class})")
      @tally[:halted] += 1
      @tally
    end

    private

    def client = @client ||= Airtable::Client.new(config: @config)

    def halt!(counter)
      @tally[counter] += 1 if counter
      @tally[:halted] += 1
      log_run
      @tally
    end

    def drain
      handled = 0
      until @stop || handled >= @config.run_cap
        ids = due.limit([ @config.batch_size, @config.run_cap - handled ].min).pluck(:id)
        break if ids.empty?

        handled += ids.size
        deliver(claim(ids))
      end
    end

    # Who is ever sent: an email, email not switched off, not staff or a test player.
    def eligible = User.analytics_included.where.not(email: [ nil, "" ]).where(email_opted_out_at: nil)

    # Players to send now: oldest first, never-sent first of all.
    def due
      eligible.where("users.loops_synced_at IS NULL OR users.loops_synced_at < ?", @now - @config.refresh_hours.hours)
              .order(Arel.sql("users.loops_synced_at ASC NULLS FIRST"), :id)
    end

    # Stamps the players (and everyone who shares one of their emails), THEN reads them, in that order on purpose: see the class comment.
    def claim(ids)
      ids = (ids + namesakes_of(ids)).uniq
      User.where(id: ids).update_all(loops_synced_at: @now)
      User.where(id: ids).order(:id).to_a
    end

    def namesakes_of(ids)
      emails = User.where(id: ids).pluck(Arel.sql("lower(btrim(users.email))"))
      eligible.where("lower(btrim(users.email)) IN (?)", emails).where.not(id: ids).pluck(:id)
    end

    # Gives the claim back (due again at once), but only on rows still carrying it: one that changed meanwhile was nulled already, and one a later
    # claim stamped is not ours.
    def release(users) = User.where(id: users.map(&:id), loops_synced_at: @now).update_all(loops_synced_at: nil)

    # Whatever goes wrong that is not Airtable's to explain gives back the claim of the batch, then goes on up to `run`, which counts a halt.
    def deliver(users)
      attempt(users)
    rescue StandardError
      release(users)
      raise
    end

    # One request for the batch. If Airtable refuses it for a value, one request per player, so a single bad row costs only itself.
    def attempt(users)
      rows = rows_for(users)
      request(rows.map(&:last))
      @tally[:sent] += rows.size
      @refused = 0
    rescue Airtable::Error::InvalidRequest => error
      return stop!(users, error) if STOP_REFUSALS.include?(error.code)
      return stop!(users, error) if refused!(error, failed: rows.size == 1)

      one_by_one(rows, users) if rows.size > 1
    rescue Airtable::Error => error
      stop!(users, error)
    end

    def one_by_one(rows, users)
      done = []
      rows.each do |ids, fields|
        begin
          request([ fields ])
          @tally[:sent] += 1
          @refused = 0
        rescue Airtable::Error::InvalidRequest => error
          return stop!(users.reject { |user| done.include?(user.id) }, error) if STOP_REFUSALS.include?(error.code) || refused!(error)
        rescue Airtable::Error => error
          return stop!(users.reject { |user| done.include?(user.id) }, error)
        end
        done.concat(ids)
      end
    end

    def request(fields)
      @tally[:requests] += 1
      client.sync_contacts(fields)
    end

    # Airtable took the request and said no to this player's values (or to a duplicate email already in the table): they keep their claim, so they are
    # tried again at the next refresh, and the rest of the run goes on. True when that is REFUSAL_STREAK refusals in a row: then it is the table.
    def refused!(error, failed: true)
      @tally[:failed] += 1 if failed
      @refused += 1
      Rails.logger.warn("loops.sync refused (#{error.code})")
      @refused >= REFUSAL_STREAK
    end

    def stop!(users, error)
      @stop = true
      @tally[:halted] += 1
      release(users)
      Rails.logger.warn("loops.sync halted (#{error.code})")
    end

    # [[user ids, { field id => value }]]: one row per email, from the namesake who signed in last, and every one of them counts as sent.
    def rows_for(users)
      ids = users.map(&:id)
      projects = Project.where(user_id: ids, active: true).pluck(:user_id, :name).to_h
      shipped = Ship.where(user_id: ids).where.not(submitted_at: nil).where.not(status: %w[draft withdrawn]).group(:user_id).maximum(:submitted_at)
      started = started_coding_at(ids)
      users.group_by { |user| user.email.to_s.strip.downcase }.map do |email, same|
        @tally[:duplicates] += same.size - 1
        user = same.max_by { |candidate| [ candidate.last_signed_in_at || Time.at(0), candidate.id ] }
        [ same.map(&:id), fields_for(user, email, projects[user.id], shipped[user.id], started) ]
      end
    end

    def fields_for(user, email, project_name, shipped_at, started)
      first, last = name_parts(user)
      fields = {
        @config.field(:email) => email,
        @config.field(:first_name) => first,
        @config.field(:last_name) => last,
        @config.field(:current_project) => project_name.to_s.strip.presence,
        @config.field(:last_shipped_at) => shipped_at&.utc&.iso8601,
        @config.field(:last_signed_in_at) => user.last_signed_in_at&.utc&.iso8601
      }.merge(unshipped_fields(user))
      fields[@config.field(:started_coding_at)] = started[user.id]&.utc&.iso8601 if started
      fields
    end

    # { user id => when Hackatime time first arrived on a project they linked }, for the players in this batch; a player with none is not in it (so their
    # field is blank: they have never coded on a connected project). The time is when the ledger recorded it (the sync that credited it), not when they typed
    # the code. Only real Hackatime time from a link they still have counts, and a staff member's simulated time never does. Nil when it cannot be read: the
    # field is then left out of every row of the batch (Loops keeps what it had) instead of wrongly saying "never".
    def started_coding_at(ids)
      HourEntry.where(user_id: ids, source: "hackatime").where("hour_entries.seconds > 0").without_staff_simulation
               .where("EXISTS (SELECT 1 FROM hackatime_links WHERE hackatime_links.user_id = hour_entries.user_id " \
                      "AND hackatime_links.hackatime_project = hour_entries.hackatime_project " \
                      "AND hackatime_links.hackatime_project <> ?)", HackatimeLink::STAFF_SIMULATION_NAME)
               .group(:user_id).minimum(:recorded_at)
    rescue StandardError => error
      Rails.logger.warn("loops.sync started coding failed (#{error.class})")
      nil
    end

    # The live project they have coded the most on since its last ship, and those hours; both blank when nothing is waiting (so Loops clears them
    # once they ship). Hours that count are exactly what pressing Ship would put on a ship, and a staff member's simulated time is left out. If it
    # cannot be worked out for this player, the two fields are left OUT of the row, not blanked: Loops keeps what it had, and the rest still goes.
    def unshipped_fields(user)
      project, seconds = user.projects.live.filter_map { |candidate| [ candidate, Ships::Window.call(candidate, simulated: false).seconds ] }
                             .select { |_, secs| secs.positive? }.max_by { |candidate, secs| [ secs, -candidate.id ] }
      hours = (seconds.to_f / 3600).round(1) if seconds
      project = nil unless hours&.positive?
      { @config.field(:unshipped_project) => project&.display_name, @config.field(:unshipped_hours) => (hours if project) }
    rescue StandardError => error
      Rails.logger.warn("loops.sync unshipped failed (#{error.class})")
      {}
    end

    # [first name, last name] from Hack Club Auth, written to two plain Airtable columns; a formula column there ("Loops - Special - setFullName", never written by
    # the app) joins them and email-tools splits the result into the contact's first and last name. A player who has not signed in since the names were kept has
    # neither, so their display name goes in the first column alone (the formula then reads it as the whole name) until their next sign-in fills both.
    def name_parts(user)
      first = user.first_name.to_s.strip.presence
      last = user.last_name.to_s.strip.presence
      first || last ? [ first, last ] : [ user.display_name.to_s.strip.presence, nil ]
    end

    # One run at a time, across processes: a session advisory lock on the database.
    def with_lock
      User.connection_pool.with_connection do |connection|
        return false unless connection.select_value("SELECT pg_try_advisory_lock(#{LOCK_KEY})")

        begin
          yield
        ensure
          connection.execute("SELECT pg_advisory_unlock(#{LOCK_KEY})")
        end
        true
      end
    end

    def log_run
      Rails.logger.info("loops.sync run #{@tally.map { |name, count| "#{name}=#{count}" }.join(' ')}") if @tally.values.any?(&:positive?)
    end
  end
end
