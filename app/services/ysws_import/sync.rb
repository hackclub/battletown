module YswsImport
  # Copies a program's approved ships from Airtable into YswsShip, so no web request ever asks Airtable (sign-in, the onboarding decision, the
  # dashboard card and staff search all read the local table through Source::Local). Each program is synced on its own (its own JobRun, "<key>:sync"):
  # by the YswsSyncJob (hourly through `rake <key>:sync` from cron, and by kick_if_stale from sign-ins and boot when a program's copy is older than
  # STALE_AFTER or empty), and by the admin's "Sync now".
  #
  # It adds or updates rows by record id and never deletes: a sync that fails (Airtable down, rate limited, slow) changes nothing, so the old rows keep serving.
  # The Airtable source's breaker and single flight apply, so a failure is not retried for a minute (longer after a 429) and two syncs never
  # overlap. Screenshots are fetched here, a few per run (Airtable's links expire within hours), and held as WebP in the row; the importer reads
  # them from there. A ship whose picture could not be fetched is tried again after a day.
  module Sync
    STALE_AFTER = 45.minutes
    SCREENSHOTS_PER_RUN = 40
    SCREENSHOT_BUDGET = 90 # seconds for all the downloads of one run
    SCREENSHOT_RETRY_AFTER = 1.day
    KICK_EVERY = 5.minutes

    Result = Data.define(:fetched, :created, :screenshots)

    @kicked_at = nil
    @kick_lock = Mutex.new

    module_function

    # One recorded run (JobRun "<program>:sync"). Returns the Result, or :skipped when the breaker is open or another sync is running. Raises when
    # Airtable fails, after recording the failure. The rake task wraps `perform` in its own JobRun.record (the cron table's rule).
    def run(source: YswsImport.remote, program: Program.find("crescent"))
      return :skipped if skip?

      JobRun.record(program.sync_job) { |counts| perform(counts, source: source, program: program) }
    end

    def skip? = Source::Airtable.breaker_open?

    # The body of a run: fills `counts`, returns the Result or :skipped (not recorded as a success: see ok_runs).
    def perform(counts, source: YswsImport.remote, program: Program.find("crescent"))
      outcome = call(source: source, program: program)
      counts.merge!(fetched: outcome.fetched, created: outcome.created, screenshots: outcome.screenshots)
      outcome
    rescue Source::Airtable::Busy
      counts[:skipped] = 1
      :skipped
    end

    # Finished successful runs that did something (a run that found another sync going is not a sync).
    def ok_runs(program = Program.find("crescent")) = JobRun.where(name: program.sync_job, status: "ok").where("counts->>'skipped' IS NULL")

    def call(source: YswsImport.remote, program: Program.find("crescent"))
      pairs = source.all_ships(program: program).uniq { |_email, ship| ship.record_id }
      now = Time.current
      held = YswsShip.where(ysws: program.key).select(YswsShip.column_names - [ "screenshot" ]).index_by(&:record_id) # never the picture bytes
      created = 0
      YswsShip.transaction do
        pairs.each do |email, ship|
          record = held[ship.record_id] || YswsShip.new(ysws: program.key, record_id: ship.record_id).tap { created += 1 }
          record.assign_attributes(attributes_for(program, email, ship, now))
          record.save!
        end
      end
      Result.new(fetched: pairs.size, created: created, screenshots: fetch_screenshots(source, program, pairs.map(&:last), now))
    end

    def attributes_for(program, email, ship, now)
      { email: email.first(254), title: ship.title.presence&.first(100) || program.fallback_title,
        description: ship.description, code_url: ship.code_url&.first(300), playable_url: ship.playable_url&.first(300),
        approved_on: ship.approved_on, hours: ship.hours, synced_at: now }
    end

    def fetch_screenshots(source, program, ships, now)
      by_id = ships.select { |ship| ship.screenshot_url.present? }.index_by(&:record_id)
      due = YswsShip.where(ysws: program.key, record_id: by_id.keys, screenshot: nil)
                    .where("screenshot_tried_at IS NULL OR screenshot_tried_at < ?", now - SCREENSHOT_RETRY_AFTER)
                    .order(Arel.sql("approved_on DESC NULLS LAST")).limit(SCREENSHOTS_PER_RUN).select(:id, :record_id)
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + SCREENSHOT_BUDGET
      stored = 0
      due.each do |held|
        bytes = Importer.screenshot(by_id.fetch(held.record_id), source, deadline)
        YswsShip.where(id: held.id).update_all(screenshot: bytes, screenshot_tried_at: Time.current)
        stored += 1 if bytes.present?
      end
      stored
    end

    # The newest finished run, for the admin page: { at:, ok:, error:, reason:, last_ok_at: } or nil when it never ran.
    def last_run(program = Program.find("crescent"))
      last = JobRun.where(name: program.sync_job).where.not(finished_at: nil).where("counts->>'skipped' IS NULL").order(started_at: :desc).first
      return unless last

      { at: last.finished_at, ok: last.ok?, error: last.error_class, reason: last.error_reason, last_ok_at: ok_runs(program).maximum(:finished_at) }
    end

    def stale?(program = Program.find("crescent"), now: Time.current)
      last = ok_runs(program).maximum(:finished_at)
      last.nil? || last < now - STALE_AFTER
    end

    # Queues a sync in the background for each program whose copy is empty or old (true when any was queued). One cheap query per program; never
    # calls Airtable; never raises. Called at sign-in and once at boot, so the copy stays fresh even where no cron line exists. At most one kick
    # every KICK_EVERY per process.
    def kick_if_stale(enabled: YswsImport.real?)
      return false unless enabled

      due = []
      @kick_lock.synchronize do
        return false if @kicked_at && @kicked_at > KICK_EVERY.ago
        return false if Source::Airtable.breaker_open?

        due = Program.all.select { |program| stale?(program) }
        return false if due.empty?

        @kicked_at = Time.current
      end
      due.each { |program| YswsSyncJob.perform_later(program.key) }
      true
    rescue StandardError => error
      Rails.logger.warn("YswsImport sync kick failed: #{error.class.name}")
      false
    end

    def reset_kick! = @kicked_at = nil
  end
end
