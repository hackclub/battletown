module Ships
  # Moves the time a ship counts when another program already counted it (behind the flag `double_claim_floor`; HackatimeNameFloor holds the dates).
  #
  #   Ships::DoubleClaimFloor.call(ship)                     # find, store and apply the cutoff for a waiting ship (the job after submit, the review page, the rake task)
  #   Ships::DoubleClaimFloor.lift!(ship, actor:, reason:)   # staff say the match was wrong: the cutoff stops counting and every ship it changed is put back
  #   Ships::DoubleClaimFloor.return_empty!(ship, actor:)    # (AUTO_RETURN_WHEN_EMPTY off, the default) a reviewer sends an emptied ship back with the standard to-do
  #
  # WHAT SETS A CUTOFF: a record of another program in the Unified YSWS DB (UnifiedYsws::DoubleClaim, read only, never raises) that is a POSSIBLE double claim,
  # was APPROVED (a record with no approval date has not counted any hours yet, so it removes nothing: `cutoff_date`) and is tied by the same code URL or the
  # same playable link. A tie by person and Hackatime project name alone stays the reviewer's blocker (STRONG_TIES). The cutoff belongs to the PERSON and the
  # Hackatime name (one HackatimeNameFloor row per name and record, the latest cutoff of a name wins), never to one ship. When the record's approval date later
  # differs from the stored one, the row follows it. A record that staff lifted is never applied again. Unified down or the flag off: nothing changes.
  #
  # WHAT HAPPENS TO THE SHIPS (under the user's row lock, then every open ship of the user, then the boss chain lock when a ship is written: the order of Ships::Submit
  # and Ships::Reject): EVERY waiting ship of the person that covers the name is looked at, whichever called us. For each one the hours are replayed from the ledger
  # by the rules the window used when the ship was submitted (Ships::Window.replay). The ship is only rewritten when that replay, WITHOUT the cutoff, reproduces the
  # numbers the ship was frozen with exactly; if it cannot, the ship is left as it is, the reviewer's own blocker stands and the page says the hours could not be
  # recalculated automatically (outcome unreproducible). Otherwise:
  # - hours are left: the waiting ship is rewritten in place (coded_seconds, daily_seconds, window_start_date) with `update_columns`, past the frozen-window validation
  #   on purpose; this service is the only writer of those columns after submit. window_end_date is kept so the name's coverage does not move. If the ship's
  #   boss is still alive its hit is worked out again; if it has fallen the boss accounting stays exactly as it was (the defeat and slayer credit stand, the hours stay
  #   spent on that boss) while the coded hours, the coins and the Unified hours drop. Nothing was paid yet: a waiting ship has no payout.
  # - nothing is left: AUTO_RETURN_WHEN_EMPTY (false today) true returns the ship for changes with the one standard to-do (config ships.double_claim_todo): hours_spent false so its
  #   window is free, boss_counted true only when its boss had fallen (as Ships::Reject.decide), the cutoff stays so the next ship counts only new time. False leaves
  #   it waiting: the reviewer sees the note and one button that returns it.
  # Each ship a cutoff changed has a ShipCutoffChange with its numbers from before, so Undo restores every one of them. A ship that is not waiting only keeps the
  # cutoff, which the next window read honors; an approved ship is never touched.
  module DoubleClaimFloor
    STRONG_TIES = %w[code_url playable_url].freeze
    # True: a ship with nothing left is returned by itself. False: it is held for the reviewer, who sees the note and a button (`return_empty!`).
    # Armand chose false on 2026-12-16 ("Hold for one click"); the constant stays so it can be flipped back.
    AUTO_RETURN_WHEN_EMPTY = false

    Result = Data.define(:status, :ship, :before, :after) do
      def changed? = %i[recomputed returned].include?(status)
    end
    # One ship a run changed, for what happens after the transaction commits.
    Move = Data.define(:ship, :status, :before, :after)
    Lifted = Data.define(:count, :moves)

    module_function

    def call(ship, now: Time.current)
      return result(:off, ship) unless HackatimeNameFloor.enabled? && HackatimeNameFloor.table_ready?
      return result(:skipped, ship) unless ship.status_submitted? || (ship.status_changes_needed? && !reshipped?(ship))

      verdict = UnifiedYsws::DoubleClaim.check(ship)
      return result(:unchecked, ship) if verdict.unchecked?

      found = cutoffs(ship, verdict)
      return result(:none, ship) if found.empty?

      apply(ship, found, now)
    end

    # The date a record's cutoff counts from, or nil for no cutoff. One small method so the rule can be flipped: only an APPROVED record has counted hours.
    # `approved_at` is an Airtable date field ("2026-12-10", no time and no zone; see UnifiedYsws::Lookup#day), so there is no timestamp to shift by a day.
    def cutoff_date(claim) = UnifiedYsws::Row.parse_date(claim.approved_at)

    # The Claims that set a cutoff, as [claim, date].
    def cutoffs(ship, verdict)
      lifted = HackatimeNameFloor.where(user_id: ship.user_id).where.not(lifted_at: nil).pluck(:source_record_id)
      verdict.possible.filter_map do |claim|
        next if (claim.kinds & STRONG_TIES).empty? || lifted.include?(claim.record_id)

        date = cutoff_date(claim)
        [ claim, date ] if date
      end
    end

    def apply(ship, found, now)
      names = Array(ship.hackatime_projects)
      return result(:none, ship) if names.empty? # saved before names were recorded: nothing says which time to leave out
      moves = []
      stored = 0
      Ship.transaction do
        lock_user(ship)
        ship.lock!
        stored = store(ship.user_id, found, names)
        moves = recompute_user(ship.user_id, now) if ship.status_submitted? || stored.positive?
      end
      finish(moves)
      mine = moves.find { |move| move.ship.id == ship.id }
      return result(mine.status, ship.reload, mine.before, mine.after) if mine
      return result(:floors_only, ship) unless ship.reload.status_submitted?

      result(:unchanged, ship)
    rescue Bosses::Chain::Busy
      result(:busy, ship)
    end

    # The person's row, then every open ship of theirs in id order (the order Ships::Submit and Ships::Reject lock in).
    def lock_user(ship)
      ship.user.lock!
      Ship.where(user_id: ship.user_id, status: Ship::OPEN_STATUSES).order(:id).lock.pluck(:id)
    end

    # One row per name and record (the unique index makes a second run a no-op); an existing row follows the record's approval date. Returns how many rows
    # were created or moved. A lifted row is never touched.
    def store(user_id, found, names)
      found.sum do |claim, date|
        names.count do |name|
          row = HackatimeNameFloor.find_or_initialize_by(user_id: user_id, hackatime_project: name, source_record_id: claim.record_id)
          next false if row.lifted?

          row.assign_attributes(cutoff_date: date, cutoff_source: "approved_at", program: claim.program.to_s.first(200), other_hours: claim.hours)
          row.changed? && row.save!
        end
      end
    end

    # Every waiting ship of the person, looked at against the standing cutoffs of its names, all planned BEFORE any is written (a ship sent back would otherwise
    # change the window the next one is replayed against). Returns the Moves.
    def recompute_user(user_id, now)
      plans = Ship.where(user_id: user_id, status: "submitted").order(:id).filter_map { |waiting| plan_ship(waiting) }
      plans.filter_map { |plan| write(plan, now) }
    end

    Plan = Data.define(:ship, :kind, :base, :daily, :change)

    # What should happen to one waiting ship: nil (nothing), or a Plan. The ship's numbers before any cutoff are the stored snapshot when a cutoff already changed
    # it, else what it holds now; they must be reproduced exactly by the replay without cutoffs, or the ship is left alone.
    def plan_ship(ship)
      change = ShipCutoffChange.live.find_by(ship_id: ship.id)
      names = Array(ship.hackatime_projects)
      floors = HackatimeNameFloor.counts_from(ship.user_id, names)
      return if floors.empty? && change.nil?

      base = change ? change.snapshot : current_numbers(ship)
      return Plan.new(ship, :unreproducible, base, nil, change) unless reproduces?(ship, base)

      daily = Window.replay(ship, floors: floors)
      before = base_daily(base)
      if change
        return if daily == ship.daily_seconds_by_date && change.outcome != "empty_pending" # already as it should be
      else
        return if daily == before # nothing of this ship is cut
      end

      kind = daily == before ? :restore : (daily.empty? ? :empty : :recomputed)
      Plan.new(ship, kind, base, daily, change)
    end

    def reproduces?(ship, base)
      replayed = Window.replay(ship, floors: {})
      replayed == base_daily(base) && replayed.values.sum == base["coded_seconds"].to_i
    end

    def current_numbers(ship)
      { "coded_seconds" => ship.coded_seconds, "daily_seconds" => ship.daily_seconds, "window_start_date" => ship.window_start_date.iso8601,
        "window_end_date" => ship.window_end_date.iso8601, "boss_hit_seconds" => ship.boss_hit_seconds }
    end

    def base_daily(base) = base["daily_seconds"].to_h { |date, seconds| [ Date.iso8601(date), seconds.to_i ] }.sort.to_h

    # Writes one plan, inside the transaction. Returns a Move.
    def write(plan, now)
      ship = plan.ship
      base = plan.base
      before = base["coded_seconds"].to_i
      case plan.kind
      when :unreproducible
        save_change(ship, "unreproducible", base, before, before, plan.change)
        Move.new(ship: ship, status: :unreproducible, before: before, after: before)
      when :empty
        fallen = boss_fallen?(ship)
        if AUTO_RETURN_WHEN_EMPTY
          give_back(ship, now, fallen: fallen)
          save_change(ship, "returned", base, before, 0, plan.change)
          Move.new(ship: ship, status: :returned, before: before, after: 0)
        else
          save_change(ship, "empty_pending", base, before, 0, plan.change)
          Move.new(ship: ship, status: :empty_pending, before: before, after: 0)
        end
      when :recomputed
        fallen = boss_fallen?(ship)
        after = plan.daily.values.sum
        hit = fallen ? [ ship.boss_hit_seconds, after ].min : boss_hit(ship, plan.daily)
        ship.update_columns(coded_seconds: after, daily_seconds: plan.daily.transform_keys(&:iso8601), window_start_date: plan.daily.keys.min,
                            window_end_date: Date.iso8601(base["window_end_date"]), boss_hit_seconds: hit, updated_at: now)
        save_change(ship, "recomputed", base, before, after, plan.change)
        Move.new(ship: ship, status: :recomputed, before: before, after: after)
      when :restore
        held = ship.coded_seconds
        restore(ship, base, now)
        plan.change.update!(restored_at: now)
        Move.new(ship: ship, status: :restored, before: held, after: before)
      end
    end

    def boss_fallen?(ship) = ship.boss_id.present? && Bosses::Chain.defeated?(ship.boss_id)

    def boss_hit(ship, daily) = BossHit.seconds(user_id: ship.user_id, project_id: ship.project_id, names: ship.hackatime_projects, seconds_by_date: daily)

    # The ship's numbers back as they were before any cutoff; its boss hit is worked out again from the other ships as they stand now (never the stale snapshot value).
    def restore(ship, base, now)
      daily = base_daily(base)
      ship.update_columns(coded_seconds: base["coded_seconds"].to_i, daily_seconds: base["daily_seconds"], window_start_date: Date.iso8601(base["window_start_date"]),
                          window_end_date: Date.iso8601(base["window_end_date"]), boss_hit_seconds: boss_hit(ship, daily), updated_at: now)
    end

    def save_change(ship, outcome, base, before, after, change)
      row = change || ShipCutoffChange.find_or_initialize_by(ship_id: ship.id)
      row.update!(user_id: ship.user_id, outcome: outcome, snapshot: base, seconds_before: before, seconds_after: after, restored_at: nil)
      row
    end

    # Nothing is left: the standard to-do, the window free again, no boss hit. The frozen numbers stay on the returned ship as they were. As Ships::Reject.decide:
    # the ship only keeps its place in its boss's damage (boss_counted) when that boss had already fallen.
    def give_back(ship, now, fallen:)
      floor = HackatimeNameFloor.standing.where(user_id: ship.user_id, hackatime_project: ship.hackatime_projects).order(cutoff_date: :desc, id: :desc).first
      todo = format_copy(Config.current.double_claim_todo, program: floor&.program.presence || "another program", hours: hours_number(floor&.other_hours),
                                                          date: short_date(floor&.cutoff_date || Date.current))
      ship.update!(status: "changes_needed", rejection_reason: RequestChanges.reason_from([ todo ]), review_todos: [ todo ], reviewer: nil, reviewed_at: now,
                   hours_spent: false, boss_counted: fallen)
    end

    # After the transaction has committed: each returned ship is told its player (the decision notifications), and the boss stage hears about the new hours.
    def finish(moves)
      moves.each do |move|
        next unless %i[recomputed returned restored].include?(move.status)

        ActiveSupport::Notifications.instrument("ship_changes_needed.battletown", ship_id: move.ship.id) if move.status == :returned
        Bosses::Live.ship_submitted(move.ship)
      end
    end

    # Staff say the match was wrong. Marks the standing cutoffs of the ship's names lifted (with the reason, audited by the caller) and puts back EVERY ship those
    # cutoffs had changed: a waiting ship goes back to its numbers from before (worked out again against any cutoff still standing), a returned ship stays in
    # changes needed with its to-do but its hours are free again. Nothing is broadcast here: the caller runs `announce` once the outer transaction has committed.
    def lift!(ship, actor:, reason:, now: Time.current)
      reason = reason.to_s.squish
      raise ArgumentError, "Say why the cutoff is wrong." if reason.empty?
      raise ArgumentError, "The reason can be up to 200 characters." if reason.length > 200

      count = 0
      moves = []
      Ship.transaction do
        lock_user(ship)
        ship.lock!
        count = HackatimeNameFloor.standing.where(user_id: ship.user_id, hackatime_project: Array(ship.hackatime_projects)).update_all(lifted_at: now, lifted_by_id: actor.id, lifted_reason: reason)
        moves = restore_user(ship.user_id, now) if count.positive?
      end
      Lifted.new(count: count, moves: moves)
    end

    # Every live change of the person, against the cutoffs that stand now: a waiting ship goes back to its numbers (or is worked out against a cutoff that still
    # stands), anything else keeps what it has and only has its change marked undone when no cutoff of its names stands any more.
    def restore_user(user_id, now)
      ShipCutoffChange.live.where(user_id: user_id).order(:ship_id).filter_map do |change|
        ship = Ship.find(change.ship_id)
        floors = HackatimeNameFloor.counts_from(user_id, Array(ship.hackatime_projects))
        waiting = ship.status_submitted?
        if waiting && change.outcome == "recomputed" && floors.empty?
          write(Plan.new(ship, :restore, change.snapshot, nil, change), now)
        elsif waiting && floors.any? && (plan = plan_ship(ship))
          write(plan, now)
        else
          change.update!(restored_at: now) if floors.empty? # returned, waiting for a reviewer, or not reproducible: nothing of the ship to put back
          nil
        end
      end
    end

    # After the outer transaction of a lift has committed.
    def announce(lifted)
      lifted.moves.each { |move| Bosses::Live.ship_submitted(move.ship) if move.ship.status_submitted? }
    end

    # (AUTO_RETURN_WHEN_EMPTY off, the default) A reviewer sends the emptied ship back with the standard to-do. Returns true when it did.
    def return_empty!(ship, now: Time.current)
      returned = false
      Ship.transaction do
        lock_user(ship)
        ship.lock!
        change = ShipCutoffChange.live.find_by(ship_id: ship.id, outcome: "empty_pending")
        next unless change && ship.status_submitted?

        give_back(ship, now, fallen: boss_fallen?(ship))
        change.update!(outcome: "returned")
        returned = true
      end
      ActiveSupport::Notifications.instrument("ship_changes_needed.battletown", ship_id: ship.id) if returned
      returned
    end

    # True for a ship the cutoff itself sent back with nothing left (a live change row says it was returned): no reviewer asked for anything, and its hours are not
    # "still yours". Read from the row, never from the to-do text. A lifted cutoff is no longer live, so the ship reads as an ordinary changes-needed one again.
    def returned?(ship) = ship.status_changes_needed? && ShipCutoffChange.live.where(ship_id: ship.id, outcome: "returned").exists?

    # "Dec 14", with the year only for another year: the format the rest of the app's pages use.
    def short_date(date, today = Date.current) = date.strftime(date.year == today.year ? "%b %-d" : "%b %-d, %Y")

    # A changes-needed ship's freed hours are shipped again when a counting ship of the person already covers its names and dates.
    def reshipped?(ship)
      names = Array(ship.hackatime_projects)
      Ship.window_taken.where(user_id: ship.user_id).where.not(id: ship.id).pluck(:hackatime_projects, :window_start_date, :window_end_date)
          .any? { |other, from, to| (other & names).any? && from <= ship.window_end_date && to >= ship.window_start_date }
    end

    # What `call` would do, written nowhere (the rake task's dry run, which works with the flag off too): { claims: [[record id, program, date, hours]], before:, after:,
    # reproducible: } or nil when Unified could not be read or no record sets a cutoff. Reads fresh (the cached verdict is left alone) and counts the cutoffs already
    # stored as well.
    def plan(ship)
      verdict = UnifiedYsws::DoubleClaim.check(ship, force: true)
      return if verdict.unchecked?

      found = cutoffs(ship, verdict)
      names = Array(ship.hackatime_projects)
      return if found.empty? || names.empty?

      stored = HackatimeNameFloor.standing.where(user_id: ship.user_id, hackatime_project: names).group(:hackatime_project).maximum(:cutoff_date)
      from = ([ found.map { |_, date| date }.max ] + stored.values).max + HackatimeNameFloor::DAYS_AFTER_CUTOFF
      base = ShipCutoffChange.live.find_by(ship_id: ship.id)&.snapshot || current_numbers(ship)
      replayed = Window.replay(ship, floors: names.index_with { from })
      return if replayed.nil?

      { claims: found.map { |claim, date| [ claim.record_id, claim.program, date, claim.hours ] }, before: base["coded_seconds"].to_i, after: replayed.values.sum,
        reproducible: reproduces?(ship, base) }
    end

    # The cutoffs that moved this ship, for the review page: [{ outcome:, program:, other_hours:, date:, before:, after: }] (one per record), from the ship's live change.
    def notes(ship)
      change = ShipCutoffChange.live.find_by(ship_id: ship.id)
      return [] unless change

      rows = HackatimeNameFloor.standing.where(user_id: ship.user_id, hackatime_project: Array(ship.hackatime_projects)).order(:id).group_by(&:source_record_id).values
      rows.map { |group| group.first }.map do |row|
        { outcome: change.outcome, program: row.program.presence || "another program", other_hours: row.other_hours, date: row.cutoff_date, before: change.seconds_before, after: change.seconds_after }
      end
    end

    # "13.9" (no unit: the copy says "hours" or "h" itself); "some" when the other program kept no figure.
    def hours_number(hours) = hours ? format("%.2f", hours.to_f).sub(/\.?0+\z/, "") : "some"

    def format_copy(text, **values) = values.reduce(text) { |out, (key, value)| out.gsub("{#{key}}", value.to_s) }

    def result(status, ship, before = nil, after = nil) = Result.new(status: status, ship: ship, before: before, after: after)
    private_class_method :cutoffs, :apply, :lock_user, :store, :recompute_user, :plan_ship, :reproduces?, :current_numbers, :base_daily, :write, :boss_fallen?, :boss_hit, :restore,
                         :save_change, :give_back, :finish, :restore_user, :hours_number, :result
  end
end
