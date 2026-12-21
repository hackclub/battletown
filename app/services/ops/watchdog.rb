module Ops
  # Looks for production faults that would otherwise sit unnoticed for days, and tells staff once a day about each (a Slack DM to every id in ADMIN_SLACK_IDS).
  # Run every 15 minutes by `ops:watchdog`. It reads job_runs, config/job_schedule.yml (through JobSchedule), the DM tables and the revision the web booted
  # on; it writes the OpsState rows that remember what it already sent, and closes job runs Orchard killed (see close_killed_runs) or a deploy replaced (close_replaced_runs). Alerts name jobs, counts and user ids, never a person's name or message.
  #
  #   stale build   a job's newest run came from a different build than the web is on, and the web has been on its build longer than the job's interval
  #                 (at least 30 minutes), so the job's image was not updated with the web's
  #   stuck job     a job with no successful run for twice its interval; a run still `running` past its time limit (the process was killed and left the row
  #                 behind); or its newest runs all failed or timed out
  #   near limit    a recent successful run that used over 80% of the job's time limit (about to start timing out)
  #   DM limit      in the last 24 hours, a person got more than one capped non-ship DM or more than two ship-ladder DMs in one local day
  class Watchdog
    # The Orchard step timeout of each job, in seconds (the cron table in the deploy runbook); a job not listed here has DEFAULT_TIMEOUT.
    TIMEOUTS = { "hackatime:sync" => 3000, "game:settle" => 1500, "dms:decide" => 1500, "notifications:dispatch" => 1800 }.freeze
    DEFAULT_TIMEOUT = 900
    NEAR_LIMIT = 0.8
    MIN_STALE_BUILD_MINUTES = 30
    FAILING_RUNS = 2
    RUN_LOOKBACK = 24.hours
    OK_LOOKBACK = 6.hours
    ALERT_EVERY = 24.hours
    SHIP_PER_DAY = 2
    OTHER_PER_DAY = 1
    ID_LIST_LIMIT = 10
    KILLED_AFTER = 2 # a run still `running` after this many times its time limit was killed by Orchard
    REPLACED_AFTER = 5.minutes # a run still `running` this long after it started, on a build the web has moved off, died with its replaced pod

    REPLACED_ERROR = "KilledByDeploy"

    Problem = Data.define(:key, :message)
    Result = Data.define(:problems, :alerted)

    def self.call(now: Time.current, adapter: Notifications::Slack.adapter) = new(now, adapter).call

    def self.timeout_for(name) = TIMEOUTS.fetch(name, DEFAULT_TIMEOUT)

    def initialize(now, adapter)
      @now = now
      @adapter = adapter
    end

    def call
      close_replaced_runs # before the checks, so a run a deploy killed is never reported as running too long
      problems = job_problems + dm_problems
      alerted = alert(problems)
      close_killed_runs # after the alert, so the run that closes a row still reports it
      Result.new(problems: problems, alerted: alerted)
    end

    # Every problem found now, each with a stable key (one alert a day per key).
    def job_problems
      entries = JobSchedule.status(now: @now).reject { |entry| entry.state == :off }
      recent = JobRun.where(name: entries.map(&:name), started_at: (@now - RUN_LOOKBACK)..).order(started_at: :desc).group_by(&:name)
      entries.flat_map do |entry|
        runs = recent.fetch(entry.name, [])
        [ stale_build(entry, runs), overdue(entry), running_too_long(entry, runs), failing(entry, runs), near_limit(entry, runs) ].compact
      end
    end

    private

    # JobRun.record never writes the end of a run Orchard killed (a timeout or a deleted pod), so its row stays `running` for good. Close each one past twice
    # its limit as failed, ending it at start plus the limit; a slow run inside twice the limit may still finish, so it is left alone.
    # Later runs then see it through the `failing` check instead of `running_too_long`.
    def close_killed_runs
      JobRun.where(status: "running").find_each do |run|
        limit = self.class.timeout_for(run.name)
        next unless @now - run.started_at > limit * KILLED_AFTER

        run.update!(status: "failed", error_class: "KilledByOrchard", finished_at: run.started_at + limit,
                    error_reason: "Orchard stopped this run at its time limit before it could finish.")
      rescue StandardError => error
        Rails.logger.warn("Ops::Watchdog: could not close a killed run: #{error.class.name}")
      end
    end

    # A deploy replaces the web pod, and the scheduled jobs run inside it: a run that was `running` on another build than the web's now is dead (its process is gone,
    # Solid Queue starts the job again on the new pod and that writes a fresh row). Close it at once as failed, after a few minutes so a run that has only just
    # started is not caught by a web revision that is about to change. A run with no revision (before revisions were recorded) is left to the time limit rule.
    # The `failing` check ignores these rows: a deploy is not the job failing.
    def close_replaced_runs
      revision, = web_revision
      return unless revision

      JobRun.where(status: "running").where.not(revision: [ nil, revision ]).where(started_at: ..(@now - REPLACED_AFTER)).find_each do |run|
        run.update!(status: "failed", error_class: REPLACED_ERROR, finished_at: @now,
                    error_reason: "A deploy replaced this run's build before it could finish.")
      rescue StandardError => error
        Rails.logger.warn("Ops::Watchdog: could not close a replaced run: #{error.class.name}")
      end
    end

    def web_revision = @web_revision ||= Ops::Revision.web || false

    def stale_build(entry, runs)
      revision, since = web_revision
      newest = runs.first
      return unless revision && newest && since

      grace = [ MIN_STALE_BUILD_MINUTES, entry.interval_minutes ].max.minutes
      return if newest.revision == revision || @now - since <= grace
      # A run from before the web's last change that predates revision tracking is told apart from a run on another build only by its time.
      return if newest.revision.nil? && newest.started_at >= since

      Problem.new("stale_build:#{entry.name}", "#{entry.name} last ran on an older build than the website (website build #{revision}, " \
                                               "job build #{newest.revision || 'unknown'}), and the website has been on its build for #{duration(@now - since)}.")
    end

    def overdue(entry)
      return unless entry.state == :stale

      last_ok = entry.last_success_at ? "last ok #{entry.last_success_at.utc.strftime('%-d %b %H:%M')} UTC" : "never ok"
      Problem.new("overdue:#{entry.name}", "#{entry.name} is overdue: no successful run for twice its #{entry.interval_minutes}-minute interval (#{last_ok}).")
    end

    def running_too_long(entry, runs)
      limit = self.class.timeout_for(entry.name)
      stuck = runs.select { |run| run.status == "running" && @now - run.started_at > limit }
      return if stuck.empty?

      Problem.new("running_too_long:#{entry.name}", "#{entry.name} has #{stuck.size} #{'run'.pluralize(stuck.size)} still marked running past its #{limit}s limit in the last 24 hours " \
                                                     "(the process was killed before it could finish; newest started #{stuck.first.started_at.utc.strftime('%H:%M')} UTC).")
    end

    # The newest runs that are over (not ok, or killed past the limit) in a row, counted from the newest; a run still inside its limit is skipped.
    def failing(entry, runs)
      limit = self.class.timeout_for(entry.name)
      finished = runs.reject { |run| (run.status == "running" && @now - run.started_at <= limit) || run.error_class == REPLACED_ERROR }
      streak = finished.take_while { |run| run.status != "ok" }
      return if streak.size < FAILING_RUNS

      last_ok = entry.last_success_at ? "last ok #{entry.last_success_at.utc.strftime('%-d %b %H:%M')} UTC" : "never ok"
      what = streak.all? { |run| run.status == "running" } ? "timed out" : "failed or timed out"
      Problem.new("failing:#{entry.name}", "#{entry.name} has #{what} #{streak.size} #{'run'.pluralize(streak.size)} in a row (#{last_ok}).")
    end

    def near_limit(entry, runs)
      limit = self.class.timeout_for(entry.name)
      slowest = runs.select { |candidate| candidate.status == "ok" && candidate.finished_at && candidate.started_at >= @now - OK_LOOKBACK }
                    .max_by { |candidate| candidate.finished_at - candidate.started_at }
      return unless slowest
      run = slowest

      seconds = (run.finished_at - run.started_at).round
      return unless seconds > limit * NEAR_LIMIT

      Problem.new("near_limit:#{entry.name}", "#{entry.name} took #{seconds}s of its #{limit}s limit (#{(seconds * 100.0 / limit).round}%); it will start timing out.")
    end

    # DMs over the daily limits (Dms::Pacing::DailyCap, ShipLadder): counts and user ids only.
    def dm_problems
      window_start = @now - 48.hours
      rows = engine_rows(window_start) + old_rows(window_start)
      return [] if rows.empty?

      zones = User.where(id: rows.map(&:first).uniq).pluck(:id, :time_zone).to_h
      per_day = Hash.new { |hash, key| hash[key] = { ship: 0, other: 0 } }
      rows.each do |user_id, kind, at|
        zone = Hours::Days.zone(zones[user_id])
        local_day = at.in_time_zone(zone).beginning_of_day
        next unless local_day + 1.day > @now - 24.hours # a local day with part of its time in the last 24 hours

        per_day[[ user_id, local_day.to_date ]][kind] += 1
      end
      over_other = per_day.select { |_, counts| counts[:other] > OTHER_PER_DAY }.keys.map(&:first).uniq
      over_ship = per_day.select { |_, counts| counts[:ship] > SHIP_PER_DAY }.keys.map(&:first).uniq
      return [] if over_other.empty? && over_ship.empty?

      parts = []
      parts << "#{over_other.size} #{over_other.size == 1 ? 'person' : 'people'} got more than #{OTHER_PER_DAY} capped non-ship message in a local day (user ids #{id_list(over_other)})" if over_other.any?
      parts << "#{over_ship.size} #{over_ship.size == 1 ? 'person' : 'people'} got more than #{SHIP_PER_DAY} ship messages in a local day (user ids #{id_list(over_ship)})" if over_ship.any?
      [ Problem.new("dm_over_limit", "DMs over the daily limit in the last 24 hours: #{parts.join('; ')}.") ]
    end

    # [user_id, :ship | :other, sent instant] for each engine DM sent since `since`, leaving out the exempt ones (intro, transactional).
    def engine_rows(since)
      ship_keys = Dms::Pacing::ShipLadder::KEYS.values
      skipped = Dms::Pacing::DailyCap::TRANSACTIONAL + [ Dms::Intro::KEY ]
      DmSend.joins(:dm_message).where(test: false, status: "sent", host_send_id: nil).where.not(dm_messages: { key: skipped })
            .where("#{DmSend::STAMP} >= ?", since).pluck(:user_id, "dm_messages.key", Arel.sql(DmSend::STAMP))
            .map { |user_id, key, at| [ user_id, ship_keys.include?(key) ? :ship : :other, at ] }
    end

    # The old notification kinds the daily cap counts, sent since `since`.
    def old_rows(since)
      Notification.where(channel: Notifications::Preferences::SLACK, kind: Dms::Pacing::DailyCap::CAPPED_OLD_KINDS, status: "sent", sent_at: since..)
                  .pluck(:user_id, :sent_at).map { |user_id, at| [ user_id, :other, at ] }
    end

    def id_list(ids)
      shown = ids.sort.first(ID_LIST_LIMIT).join(", ")
      ids.size > ID_LIST_LIMIT ? "#{shown} and #{ids.size - ID_LIST_LIMIT} more" : shown
    end

    def duration(seconds) = ActionController::Base.helpers.distance_of_time_in_words(seconds)

    # Sends each problem not already sent in the last 24 hours, as one DM per staff Slack id, and remembers it only when at least one DM was delivered
    # (so a Slack outage means the next run tries again). Returns how many problems were sent.
    def alert(problems)
      ids = Notifications::Slack::Recipients.admin_ids
      sent = 0
      problems.each do |problem|
        state = OpsState.read("alert:#{problem.key}")
        next if state&.changed_at && state.changed_at > @now - ALERT_EVERY
        next if ids.empty?

        text = "Battletown jobs: #{problem.message}"
        delivered = ids.count { |slack_id| deliver(slack_id, text) }
        next unless delivered.positive?

        OpsState.write("alert:#{problem.key}", problem.message.first(500), now: @now, force: true)
        sent += 1
      end
      sent
    end

    def deliver(slack_id, text)
      @adapter.deliver_dm(slack_id: slack_id, text: text).ok?
    rescue StandardError => error
      Rails.logger.warn("Ops::Watchdog: could not send an alert: #{error.class.name}")
      false
    end
  end
end
