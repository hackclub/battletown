module Ships
  # Moves the time a ship counts when another program already counted it (behind the flag `double_claim_floor`; HackatimeNameFloor holds the dates).
  #
  #   Ships::DoubleClaimFloor.call(ship)                     # find, store and apply the cutoff for a waiting ship (the job after submit, the review page, the rake task)
  #   Ships::DoubleClaimFloor.lift!(ship, actor:, reason:)   # staff say the match was wrong (Undo, on a WAITING ship): the cutoff stops counting and every waiting ship it changed is put back
  #
  # WHAT SETS A CUTOFF: a record of another program in the Unified YSWS DB (UnifiedYsws::DoubleClaim, read only, never raises) that is a POSSIBLE double claim,
  # was APPROVED (a record with no approval date has not counted any hours yet, so it removes nothing: `cutoff_date`) and is tied by the same code URL or the
  # same playable link. A tie by person and Hackatime project name alone stays the reviewer's blocker (STRONG_TIES). The cutoff belongs to the PERSON and the
  # Hackatime name (one HackatimeNameFloor row per name and record, the latest cutoff of a name wins), never to one ship. When the record's approval date later
  # is LATER than the stored one, the row follows it (never earlier, never from a blank date). A cutoff never goes away by itself: only a reviewer's Undo lifts it, and a
  # record that was lifted is never applied again. Unified down or the flag off: nothing changes.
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
  # - nothing is left: the ship is NOT held and NOT sent back. It keeps its numbers (the ones it was submitted with, restored if an earlier cut had changed them) and stays
  #   in the queue with a note ("outcome empty"). Its window still starts before the other program's approval, so the `double_claim` blocker (Ships::ApprovalBlockers) still
  #   stands, and the review page opens with Reject as the default (data-review-checklist-default-reject-value). The reviewer decides; nothing is automatic.
  # Each WAITING ship a cutoff changed has a ShipCutoffChange with its numbers from before (the ORIGINAL ones, from before the first cut, even when a second record
  # later empties it), so Undo restores every one of them. A ship that is not waiting (sent back, approved, rejected) only keeps the cutoff, which the next window
  # read honors: Undo is refused on it and a lift started from another ship leaves it exactly as it is; an approved ship is never touched.
  module DoubleClaimFloor
    STRONG_TIES = %w[code_url playable_url].freeze
    Result = Data.define(:status, :ship, :before, :after) do
      def changed? = status == :recomputed
    end
    # One ship a run changed, for what happens after the transaction commits.
    Move = Data.define(:ship, :status, :before, :after)
    Lifted = Data.define(:count, :moves)

    module_function

    def call(ship, now: nil)
      return result(:off, ship) unless HackatimeNameFloor.enabled? && HackatimeNameFloor.table_ready?
      return result(:skipped, ship) unless ship.status_submitted? || (ship.status_changes_needed? && !reshipped?(ship))

      verdict = UnifiedYsws::DoubleClaim.check(ship)
      return result(:unchecked, ship) if verdict.unchecked?

      found = cutoffs(ship, verdict)
      names = Array(ship.hackatime_projects)
      return result(:none, ship) if names.empty? || (found.empty? && !standing_on?(ship.user_id, names))

      apply(ship, verdict, found, now)
    end

    # The rows for these cutoffs, written ahead of a ship by Ships::ShippedElsewhere (the same rows a submit's job writes). Returns how many were created.
    def store_floors(user_id, found, names) = store(user_id, found, names)

    def standing_on?(user_id, names) = HackatimeNameFloor.standing.where(user_id: user_id, hackatime_project: names).exists?

    # The date a record's cutoff counts from, or nil for no cutoff. One small method so the rule can be flipped: only an APPROVED record has counted hours.
    # `approved_at` is an Airtable date field ("2026-12-10", no time and no zone; see UnifiedYsws::Lookup#day), so there is no timestamp to shift by a day.
    # A date after today (in the app's time zone) is a record not yet approved: it sets no cutoff and moves none.
    def cutoff_date(claim)
      date = UnifiedYsws::Row.parse_date(claim.approved_at)
      date if date && date <= Date.current
    end

    # The Claims that set a cutoff, as [claim, date].
    def cutoffs(ship, verdict)
      lifted = HackatimeNameFloor.where(user_id: ship.user_id).where.not(lifted_at: nil).pluck(:source_record_id)
      verdict.possible.filter_map do |claim|
        next if (claim.kinds & STRONG_TIES).empty? || lifted.include?(claim.record_id)

        date = cutoff_date(claim)
        [ claim, date ] if date
      end
    end

    # `now` is taken once the user's row is locked, so every stamp the run writes comes after the wait for the lock (and after the Unified call), never before it.
    def apply(ship, verdict, found, now)
      names = Array(ship.hackatime_projects)
      moves = []
      Ship.transaction do
        lock_user(ship)
        ship.lock!
        now ||= Time.current
        moved = follow_later_dates(ship, verdict, now)
        stored = store(ship.user_id, found, names)
        moves += recompute_user(ship.user_id, now) if ship.status_submitted? || stored.positive? || moved.positive?
      end
      finish(moves)
      mine = moves.reverse.find { |move| move.ship.id == ship.id }
      return result(mine.status, ship.reload, mine.before, mine.after) if mine
      return result(:floors_only, ship) unless ship.reload.status_submitted?

      result(:unchanged, ship)
    rescue Bosses::Chain::Busy
      result(:busy, ship)
    end

    # The stored cutoffs of the ship's names, looked at again BY RECORD ID against what Unified holds now: a record whose approval date is LATER than the stored one
    # moves its row to the new date (the history keeps the old one). Nothing else changes a stored cutoff on its own: a record that is gone, has no date, or has an
    # earlier one is left as it is (the list covers every name of the person, so one ship's answer proves nothing about a record). Only a reviewer's Undo lifts one.
    # Returns how many rows moved.
    def follow_later_dates(ship, verdict, now)
      by_id = verdict.claims.index_by(&:record_id)
      HackatimeNameFloor.standing.where(user_id: ship.user_id, hackatime_project: Array(ship.hackatime_projects)).order(:id).count do |row|
        date = (claim = by_id[row.source_record_id]) && cutoff_date(claim)
        next false unless date && date > row.cutoff_date

        row.move_to!(date, now: now)
        true
      end
    end

    # The person's row, then every open ship of theirs in id order (the order Ships::Submit and Ships::Reject lock in).
    def lock_user(ship)
      ship.user.lock!
      Ship.where(user_id: ship.user_id, status: Ship::OPEN_STATUSES).order(:id).lock.pluck(:id)
    end

    # One row per name and record (the unique index makes a second run a no-op). A row that was lifted is never touched, not even to refresh its figures. Returns
    # how many rows were created.
    def store(user_id, found, names)
      found.sum do |claim, date|
        names.count do |name|
          row = HackatimeNameFloor.find_or_initialize_by(user_id: user_id, hackatime_project: name, source_record_id: claim.record_id)
          next false if row.lifted?

          row.assign_attributes(program: claim.program.to_s.first(200), other_hours: claim.hours)
          created = row.new_record?
          row.assign_attributes(cutoff_date: date, cutoff_source: "approved_at") if created
          row.save! if created || row.changed?
          created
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
    def plan_ship(ship, floors: nil)
      change = ShipCutoffChange.live.find_by(ship_id: ship.id)
      names = Array(ship.hackatime_projects)
      floors ||= HackatimeNameFloor.counts_from(ship.user_id, names, force: true) # read whatever the flag says: Undo and the notes keep working with it off
      return if floors.empty? && change.nil?

      base = change ? change.snapshot : current_numbers(ship)
      return Plan.new(ship, :unreproducible, base, nil, change) unless reproduces?(ship, base)

      daily = Window.replay(ship, floors: floors)
      before = base_daily(base)
      if change
        return if daily == ship.daily_seconds_by_date && change.outcome != "empty" # already as it should be
      else
        return if daily == before # nothing of this ship is cut
      end

      # A cutoff that stood when the ship was submitted and has been lifted since would leave MORE than the ship holds: a cutoff only ever takes time away.
      if daily.any? { |date, seconds| seconds > before[date].to_i }
        return unless change

        daily = before
      end
      kind = daily == before ? :restore : (daily.empty? ? :empty : :recomputed)
      return if kind == :restore && change.nil?

      Plan.new(ship, kind, base, daily, change)
    end

    # The ship's frozen numbers must come back from the ledger by the rules it was submitted under: the same coverage by earlier ships AND the cutoffs that stood
    # at its submit time (rows created before then and not lifted by then, each with the date it held then). Without those a ship submitted under a standing cutoff
    # would never reproduce.
    def reproduces?(ship, base)
      floors = HackatimeNameFloor.counts_at(ship.user_id, Array(ship.hackatime_projects), at: ship.submitted_at)
      replayed = Window.replay(ship, floors: floors)
      !replayed.nil? && replayed == base_daily(base) && replayed.values.sum == base["coded_seconds"].to_i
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
        return if plan.change && plan.change.outcome != "unreproducible" # a live recomputed or empty change is never overwritten: Undo needs its snapshot

        save_change(ship, "unreproducible", base, before, before, plan.change)
        Move.new(ship: ship, status: :unreproducible, before: before, after: before)
      when :empty
        restore(ship, base, now) if ship.coded_seconds != before || ship.daily_seconds_by_date != base_daily(base) # an earlier cut left partial numbers: the ship holds its ORIGINAL ones again, the snapshot Undo restores
        save_change(ship, "empty", base, before, 0, plan.change)
        Move.new(ship: ship, status: :empty, before: before, after: 0)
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
    # A boss that has fallen is left alone (its defeat and the hit this ship dealt stand), as in a rewrite; the chain lock is taken to find out (Bosses::Chain::Busy).
    def restore(ship, base, now)
      daily = base_daily(base)
      hit = boss_fallen?(ship) ? ship.boss_hit_seconds : boss_hit(ship, daily)
      ship.update_columns(coded_seconds: base["coded_seconds"].to_i, daily_seconds: base["daily_seconds"], window_start_date: Date.iso8601(base["window_start_date"]),
                          window_end_date: Date.iso8601(base["window_end_date"]), boss_hit_seconds: hit, updated_at: now)
    end

    def save_change(ship, outcome, base, before, after, change)
      row = change || ShipCutoffChange.find_or_initialize_by(ship_id: ship.id)
      row.update!(user_id: ship.user_id, outcome: outcome, snapshot: base, seconds_before: before, seconds_after: after, restored_at: nil)
      row
    end

    # After the transaction has committed: the boss stage hears about the new hours.
    def finish(moves)
      moves.each { |move| Bosses::Live.ship_submitted(move.ship) if %i[recomputed restored].include?(move.status) }
    end

    # Staff say the match was wrong. Marks the standing cutoff of ONE record on the ship's names lifted (`record_id`; nil lifts every record standing on them), with
    # the reason (audited by the caller), and puts back every WAITING ship that cutoff had changed: it goes back to its numbers from before (worked out again against
    # any cutoff still standing). Undo is only for a waiting ship (ArgumentError on a sent-back, approved or any other ship); another ship of the person that is not
    # waiting, though the same record cut it, is left exactly as it is. Nothing is broadcast here: the caller runs `announce` once the outer transaction has committed. Works with the flag off: the rows are read whatever it says.
    def lift!(ship, actor:, reason:, record_id: nil, now: nil)
      reason = reason.to_s.squish
      raise ArgumentError, "Say why the cutoff is wrong." if reason.empty?
      raise ArgumentError, "The reason can be up to 200 characters." if reason.length > 200

      count = 0
      moves = []
      Ship.transaction do
        lock_user(ship)
        ship.lock!
        raise ArgumentError, "Undo is only for a ship that is waiting for review." unless ship.status_submitted?

        now ||= Time.current
        rows = HackatimeNameFloor.standing.where(user_id: ship.user_id, hackatime_project: Array(ship.hackatime_projects))
        rows = rows.where(source_record_id: record_id) if record_id.present?
        count = rows.update_all(lifted_at: now, lifted_by_id: actor.id, lifted_reason: reason)
        moves = restore_user(ship.user_id, now) if count.positive?
      end
      Lifted.new(count: count, moves: moves)
    end

    # Every live change of the person, against the cutoffs that stand now (read whatever the flag says):
    # - a waiting ship that was rewritten goes back to its numbers whatever else happens (a snapshot is never left behind), then is worked out again against any
    #   cutoff that still stands;
    # - a ship that is not waiting (sent back, approved, rejected) keeps its change and its note and is left exactly as it is;
    # - anything else keeps what it has and only has its change marked undone when no cutoff of its names stands any more.
    def restore_user(user_id, now)
      ShipCutoffChange.live.where(user_id: user_id).order(:ship_id).flat_map do |change|
        ship = Ship.find(change.ship_id)
        floors = HackatimeNameFloor.counts_from(user_id, Array(ship.hackatime_projects), force: true)
        if !ship.status_submitted?
          [] # a ship that was sent back, approved or decided stays as it is
        elsif ship.status_submitted? && change.outcome == "recomputed"
          moves = [ write(Plan.new(ship, :restore, change.snapshot, nil, change), now) ]
          ship.reload
          plan = plan_ship(ship, floors: floors) if floors.any?
          moves << write(plan, now) if plan
          moves
        elsif ship.status_submitted? && floors.any? && (plan = plan_ship(ship, floors: floors))
          [ write(plan, now) ]
        else
          change.update!(restored_at: now) if floors.empty? # nothing left, or not reproducible: nothing of the ship to put back
          []
        end
      end.compact
    end

    # After the outer transaction of a lift has committed.
    def announce(lifted)
      lifted.moves.each { |move| Bosses::Live.ship_submitted(move.ship) if move.ship.status_submitted? }
    end

    # "Dec 14", with the year only for another year: the format the rest of the app's pages use.
    def short_date(date, today = Date.current) = date.strftime(date.year == today.year ? "%b %-d" : "%b %-d, %Y")

    # A changes-needed ship's freed hours are shipped again when a counting ship of the person already covers its names and dates.
    def reshipped?(ship)
      names = Array(ship.hackatime_projects)
      Ship.window_taken.where(user_id: ship.user_id).where.not(id: ship.id).pluck(:hackatime_projects, :window_start_date, :window_end_date)
          .any? { |other, from, to| (other & names).any? && from <= ship.window_end_date && to >= ship.window_start_date }
    end

    # What `call` would do, written nowhere (the rake task's dry run, which works with the flag off too): nil when Unified could not be read or no record sets a
    # cutoff, else { claims: [[record id, program, date, hours]], ships: [{ ship:, status:, before:, after: }] }. It goes by the very plan APPLY follows: the same
    # per-name cutoffs (the stored ones and the found ones, the latest per name), the same `plan_ship` for EVERY waiting ship of the person that they touch (not
    # only this one), and `reshipped?` for a ship in changes needed. `status` is :empty, :recomputed, :unreproducible or :floors_only (a changes-needed
    # ship only has the cutoff stored). Reads fresh (the cached verdict is left alone) and writes nothing.
    def plan(ship)
      return unless ship.status_submitted? || (ship.status_changes_needed? && !reshipped?(ship))

      verdict = UnifiedYsws::DoubleClaim.check(ship, force: true)
      return if verdict.unchecked?

      found = cutoffs(ship, verdict)
      names = Array(ship.hackatime_projects)
      return if found.empty? || names.empty?

      floors = hypothetical_floors(ship.user_id, names, found)
      ships = ship.status_submitted? ? waiting_ships_touched(ship.user_id, floors) : []
      listed = ships.filter_map do |waiting|
        planned = plan_ship(waiting, floors: floors.slice(*Array(waiting.hackatime_projects)))
        next unless planned

        status = { unreproducible: :unreproducible, empty: :empty, recomputed: :recomputed, restore: nil }.fetch(planned.kind)
        { ship: waiting, status: status, before: planned.base["coded_seconds"].to_i, after: planned.daily&.values&.sum || planned.base["coded_seconds"].to_i } if status
      end
      listed = [ { ship: ship, status: :floors_only, before: ship.coded_seconds, after: ship.coded_seconds } ] if ship.status_changes_needed?
      { claims: found.map { |claim, date| [ claim.record_id, claim.program, date, claim.hours ] }, ships: listed }
    end

    # { name => the first counted date } as APPLY would leave the rows: the standing cutoffs and the found ones, the latest per name.
    def hypothetical_floors(user_id, names, found)
      stored = HackatimeNameFloor.standing.where(user_id: user_id, hackatime_project: names).group(:hackatime_project).maximum(:cutoff_date)
      names.to_h { |name| [ name, ([ stored[name] ] + found.map { |_, date| date }).compact.max + HackatimeNameFloor::DAYS_AFTER_CUTOFF ] }
    end

    # Every waiting ship of the person that covers one of the names with a cutoff.
    def waiting_ships_touched(user_id, floors)
      Ship.where(user_id: user_id, status: "submitted").order(:id).select { |waiting| (Array(waiting.hackatime_projects) & floors.keys).any? }
    end

    # The cutoffs that moved this ship, for the review page, one per record: [{ record_id:, outcome:, program:, other_hours:, date:, before:, after: }], from the
    # ship's live change, whatever the ship's status (a ship that is no longer waiting keeps its note, with no Undo) and whatever the flag says.
    def notes(ship)
      return [] unless HackatimeNameFloor.table_ready?

      change = ShipCutoffChange.live.find_by(ship_id: ship.id)
      return [] unless change

      scope = ship.status_submitted? ? HackatimeNameFloor.standing : HackatimeNameFloor # a ship that is not waiting keeps its note even if a lift started from another ship ended the cutoff
      rows = scope.where(user_id: ship.user_id, hackatime_project: Array(ship.hackatime_projects)).order(:id).group_by(&:source_record_id).values
      rows.map { |group| group.first }.map do |row|
        { record_id: row.source_record_id, outcome: change.outcome, program: row.program.presence || "another program", other_hours: row.other_hours, date: row.cutoff_date,
          before: change.seconds_before, after: change.seconds_after }
      end
    end

    # "13.9" (no unit: the copy says "hours" or "h" itself); "some" when the other program kept no figure.
    def hours_number(hours) = hours ? format("%.2f", hours.to_f).sub(/\.?0+\z/, "") : "some"

    def format_copy(text, **values) = values.reduce(text) { |out, (key, value)| out.gsub("{#{key}}", value.to_s) }

    def result(status, ship, before = nil, after = nil) = Result.new(status: status, ship: ship, before: before, after: after)
    private_class_method :cutoffs, :apply, :lock_user, :store, :recompute_user, :plan_ship, :reproduces?, :current_numbers, :base_daily, :write, :boss_fallen?, :boss_hit, :restore,
                         :save_change, :finish, :restore_user, :hours_number, :result, :follow_later_dates, :standing_on?, :hypothetical_floors, :waiting_ships_touched
  end
end
