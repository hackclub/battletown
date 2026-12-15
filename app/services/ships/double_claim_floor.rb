module Ships
  # Moves the time a ship counts when another program already counted it (behind the flag `double_claim_floor`; HackatimeNameFloor holds the dates).
  #
  #   Ships::DoubleClaimFloor.call(ship)            # find, store and apply the cutoff for a waiting ship (the job after submit, the review page, the rake task)
  #   Ships::DoubleClaimFloor.lift!(ship, actor:, reason:)   # staff say the match was wrong: the cutoff stops counting and a waiting ship gets its hours back
  #
  # WHAT SETS A CUTOFF: a record of another program in the Unified YSWS DB (UnifiedYsws::DoubleClaim, read only, never raises) that is a POSSIBLE double
  # claim AND tied by the same code URL or the same playable link. A tie by person and Hackatime project name alone stays the reviewer's blocker
  # (STRONG_TIES). The cutoff date is the record's approval date, else its creation date; with neither, nothing is set. Each of the ship's Hackatime names gets
  # one HackatimeNameFloor row per record, and the latest cutoff of a name wins. Time up to the cutoff is left out (HackatimeNameFloor::DAYS_AFTER_CUTOFF).
  # A record that staff lifted is never applied again. Unified down or the flag off: nothing changes.
  #
  # WHAT HAPPENS TO THE SHIP (under the user's row lock, then the project's open ships, then the ship, the order Ships::Reject uses):
  # - hours are left: a SUBMITTED ship is rewritten in place (coded_seconds, daily_seconds, window_start_date, boss_hit_seconds) with `update_columns`, past
  #   the frozen-window validation on purpose; this service is the only writer of those columns after submit. window_end_date is kept so the
  #   name's coverage does not move. Boss damage is derived from `COALESCE(approved_seconds, coded_seconds) - boss_hit_seconds` (Bosses::Damage), so the boss
  #   simply sees the smaller ship; a defeat already recorded is never undone (Ships::Approve says the same), and the dashboard is told (Bosses::Live).
  #   Coins at approval and the Unified row's hours read the ship's own snapshot, so they follow. Nothing was paid yet: a waiting ship has no payout.
  # - nothing is left: the ship is returned for changes with the one standard to-do (config ships.double_claim_todo), boss_counted false so it deals no
  #   damage and earns no slayer credit, hours_spent false so its window is free; the floor stays, so the player's next ship counts only new time.
  # A ship that is not waiting (changes needed) only gets the floor stored, which the next window read honors.
  module DoubleClaimFloor
    STRONG_TIES = %w[code_url playable_url].freeze
    Result = Data.define(:status, :ship, :before, :after) do
      def changed? = %i[recomputed returned].include?(status)
    end

    module_function

    def call(ship, now: Time.current)
      return result(:off, ship) unless HackatimeNameFloor.enabled?
      return result(:skipped, ship) unless ship.status_submitted? || ship.status_changes_needed?

      verdict = UnifiedYsws::DoubleClaim.check(ship)
      return result(:unchecked, ship) if verdict.unchecked?

      found = cutoffs(ship, verdict)
      return result(:none, ship) if found.empty?

      apply(ship, found, now)
    end

    # The Claims that set a cutoff, as [claim, date, source].
    def cutoffs(ship, verdict)
      lifted = HackatimeNameFloor.where(user_id: ship.user_id).where.not(lifted_at: nil).pluck(:source_record_id)
      verdict.possible.filter_map do |claim|
        next if (claim.kinds & STRONG_TIES).empty? || lifted.include?(claim.record_id)

        if (date = UnifiedYsws::Row.parse_date(claim.approved_at))
          [ claim, date, "approved_at" ]
        elsif (date = UnifiedYsws::Row.parse_date(claim.created_at))
          [ claim, date, "created_at" ]
        end
      end
    end

    def apply(ship, found, now)
      names = Array(ship.hackatime_projects)
      return result(:none, ship) if names.empty? # saved before names were recorded: nothing says which time to leave out
      outcome = nil
      returned = nil
      Ship.transaction do
        ship.user.lock!
        Ship.where(project_id: ship.project_id, status: Ship::OPEN_STATUSES).order(:id).lock.pluck(:id)
        ship.lock!
        next outcome = result(:skipped, ship) unless ship.status_submitted? || ship.status_changes_needed?

        base = base_snapshot(ship)
        fresh = store(ship, found, names, base)
        next outcome = result(:unchanged, ship) if fresh.zero?
        next outcome = result(:floors_only, ship) unless ship.status_submitted?

        outcome, returned = rewrite(ship, base, now)
      end
      finish(ship, outcome, returned)
      outcome
    end

    # One row per name and record (the unique index makes a second run a no-op); returns how many were new.
    def store(ship, found, names, base)
      found.sum do |claim, date, source|
        names.count do |name|
          HackatimeNameFloor.create_with(cutoff_date: date, cutoff_source: source, program: claim.program.to_s.first(200), other_hours: claim.hours, ship_id: ship.id,
                                         seconds_before: base["coded_seconds"], snapshot: base)
                            .find_or_create_by!(user_id: ship.user_id, hackatime_project: name, source_record_id: claim.record_id)
                            .previously_new_record?
        end
      end
    end

    # The ship's hours as they were before any cutoff: the oldest stored snapshot of this ship, else what the ship holds now.
    def base_snapshot(ship)
      HackatimeNameFloor.where(ship_id: ship.id).where.not(snapshot: {}).order(:id).pick(:snapshot) || {
        "coded_seconds" => ship.coded_seconds, "daily_seconds" => ship.daily_seconds, "window_start_date" => ship.window_start_date.iso8601,
        "window_end_date" => ship.window_end_date.iso8601, "boss_hit_seconds" => ship.boss_hit_seconds
      }
    end

    # Writes the ship from `base` less the time every standing floor of its names leaves out. Returns [Result, ship returned?].
    def rewrite(ship, base, now)
      daily = base["daily_seconds"].transform_keys { |date| Date.iso8601(date) }.transform_values(&:to_i)
      left = daily.merge(excluded(ship, daily)) { |_date, held, out| [ held - out, 0 ].max }.select { |_, seconds| seconds.positive? }.sort.to_h
      before = base["coded_seconds"]
      after = left.values.sum
      standing(ship).update_all(seconds_after: after)
      return [ give_back(ship, now, before), true ] if left.empty?

      hit = BossHit.seconds(user_id: ship.user_id, project_id: ship.project_id, names: ship.hackatime_projects, seconds_by_date: left)
      ship.update_columns(coded_seconds: after, daily_seconds: left.transform_keys(&:iso8601), window_start_date: left.keys.min, boss_hit_seconds: hit,
                          window_end_date: Date.iso8601(base["window_end_date"]), updated_at: now)
      [ Result.new(status: :recomputed, ship: ship, before: before, after: after), false ]
    end

    # { date => seconds the floors take out }: for each floored name, its ledger time on the ship's dates before the name's first counted day that the
    # ship's snapshot held (recorded up to its submit time), as the ledger nets it per date. Never more than the ship holds on that date (see `rewrite`).
    def excluded(ship, daily, floors = nil)
      floors ||= standing(ship).group(:hackatime_project).maximum(:cutoff_date).transform_values { |date| date + HackatimeNameFloor::DAYS_AFTER_CUTOFF }
      floors.each_with_object(Hash.new(0)) do |(name, from), out|
        scope = HourEntry.where(user_id: ship.user_id, hackatime_project: name, local_date: daily.keys.min...from)
        scope = scope.where("recorded_at <= ?", ship.submitted_at) if ship.submitted_at
        scope.group(:local_date).sum(:seconds).each { |date, seconds| out[date] += seconds if seconds.positive? && daily.key?(date) }
      end
    end

    # What `call` would do, written nowhere (the rake task's dry run, which works with the flag off too): { claims: [[record id, program, date, hours]], before:, after: } or
    # nil when Unified could not be read or no record sets a cutoff. Reads the ledger only.
    def plan(ship)
      verdict = UnifiedYsws::DoubleClaim.check(ship)
      return if verdict.unchecked?

      found = cutoffs(ship, verdict)
      names = Array(ship.hackatime_projects)
      return if found.empty? || names.empty?

      daily = ship.daily_seconds_by_date
      from = found.map { |_, date, _| date }.max + HackatimeNameFloor::DAYS_AFTER_CUTOFF
      out = excluded(ship, daily, names.index_with { from })
      after = daily.sum { |date, seconds| [ seconds - out.fetch(date, 0), 0 ].max }
      { claims: found.map { |claim, date, _| [ claim.record_id, claim.program, date, claim.hours ] }, before: ship.coded_seconds, after: after }
    end

    def standing(ship) = HackatimeNameFloor.standing.where(ship_id: ship.id)

    # Nothing is left: the standard to-do, the window free again, no boss hit. The frozen numbers stay on the returned ship as they were.
    def give_back(ship, now, before)
      floor = standing(ship).order(cutoff_date: :desc, id: :desc).first
      todo = format_copy(Config.current.double_claim_todo, program: floor.program.presence || "another program", hours: hours_number(floor.other_hours),
                                                          date: short_date(floor.cutoff_date))
      ship.update!(status: "changes_needed", rejection_reason: RequestChanges.reason_from([ todo ]), review_todos: [ todo ], reviewer: nil, reviewed_at: now,
                   hours_spent: false, boss_counted: false)
      Result.new(status: :returned, ship: ship, before: before, after: 0)
    end

    def finish(ship, outcome, returned)
      return unless outcome&.changed?

      ActiveSupport::Notifications.instrument("ship_changes_needed.battletown", ship_id: ship.id) if returned
      Bosses::Live.ship_submitted(ship)
    end

    # Staff say the match was wrong. Marks the ship's cutoffs lifted (with the reason, audited by the caller); a waiting ship is rewritten from its original
    # snapshot less any cutoff still standing. A returned ship stays returned: its next window read has the time back.
    def lift!(ship, actor:, reason:, now: Time.current)
      reason = reason.to_s.squish
      raise ArgumentError, "Say why the cutoff is wrong." if reason.empty?
      raise ArgumentError, "The reason can be up to 200 characters." if reason.length > 200

      lifted = 0
      Ship.transaction do
        ship.user.lock!
        Ship.where(project_id: ship.project_id, status: Ship::OPEN_STATUSES).order(:id).lock.pluck(:id)
        ship.lock!
        base = base_snapshot(ship)
        lifted = standing(ship).update_all(lifted_at: now, lifted_by_id: actor.id, lifted_reason: reason)
        next if lifted.zero? || !ship.status_submitted?

        if standing(ship).exists?
          rewrite(ship, base, now)
        else
          ship.update_columns(coded_seconds: base["coded_seconds"], daily_seconds: base["daily_seconds"], window_start_date: Date.iso8601(base["window_start_date"]),
                              window_end_date: Date.iso8601(base["window_end_date"]), boss_hit_seconds: base["boss_hit_seconds"].to_i, updated_at: now)
        end
      end
      Bosses::Live.ship_submitted(ship) if lifted.positive? && ship.status_submitted?
      lifted
    end

    # The cutoffs that moved this ship, for the review page: [{ program:, hours:, date:, before:, after: }] (one per record).
    def notes(ship)
      HackatimeNameFloor.standing.where(ship_id: ship.id).order(:id).group_by(&:source_record_id).values.map do |rows|
        row = rows.first
        { program: row.program.presence || "another program", other_hours: row.other_hours, date: row.cutoff_date, before: row.seconds_before, after: rows.map(&:seconds_after).compact.min }
      end
    end

    # True for a ship the cutoff itself sent back with nothing left (a standing cutoff row names it and holds 0 seconds): no reviewer asked for anything, and its
    # hours are not "still yours". Read from the rows, never from the to-do text. A lifted cutoff is no longer standing, so the ship reads as an ordinary
    # changes-needed one again.
    def returned?(ship) = ship.status_changes_needed? && standing(ship).where(seconds_after: 0).exists?

    # "Dec 14", with the year only for another year: the format the rest of the app's pages use.
    def short_date(date, today = Date.current) = date.strftime(date.year == today.year ? "%b %-d" : "%b %-d, %Y")

    # "13.9" (no unit: the copy says "hours" or "h" itself); "some" when the other program kept no figure.
    def hours_number(hours) = hours ? format("%.2f", hours.to_f).sub(/\.?0+\z/, "") : "some"

    def format_copy(text, **values) = values.reduce(text) { |out, (key, value)| out.gsub("{#{key}}", value.to_s) }

    def result(status, ship) = Result.new(status: status, ship: ship, before: nil, after: nil)
    private_class_method :cutoffs, :apply, :store, :base_snapshot, :rewrite, :excluded, :standing, :give_back, :finish, :hours_number, :result
  end
end
