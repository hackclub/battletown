module Ships
  # The coded time a project could ship right now, read from the hours ledger.
  #
  # It is the net seconds of the user's ledger entries whose `hackatime_project` is one of the Hackatime projects
  # linked to the project, never before the user's first counted date (`Hours::Days.first_counted_date`: hours coded
  # before signing up earn no coins) or the program's project time cutoff (`ships.project_time_from`, see `first_date`). Coverage belongs to the Hackatime project name, not to the project it is linked
  # to now: each name counts from the local date AFTER the window end of the user's last ship that still counts
  # (`Ship.window_taken`: submitted or approved; a rejected or withdrawn ship gives its window back, except a ship rejected after its boss was
  # defeated, whose hours stay spent so one hour never hits two bosses) and covered that name
  # (`ships.hackatime_projects`), whichever project that ship was on, or from the beginning when there is none. So
  # moving a link to another project never ships the same hours twice, and two projects never hold the same hours in
  # waiting ships. A ship saved before names were recorded (empty `hackatime_projects`) keeps the old rule: it covers
  # whatever is linked to its own project now. Entries without a Hackatime project (manual credits) and other
  # projects' time are never included; manual and adjustment entries that carry a name follow the same per-name rule.
  # Dates are the frozen local dates on the entries, so time zones and daylight saving are already settled there.
  #
  # A name another program already counted (HackatimeNameFloor, behind the flag `double_claim_floor`) also counts only from its floor date, whatever the ships
  # say: the time up to the other program's cutoff is never on a window.
  #
  # `hackatime_projects` is every name linked to the project when the window was read: Ships::Submit freezes it on
  # the ship as the names that ship covers up to its `end_date`.
  #
  # `simulated: false` leaves a staff member's simulated time (HourEntry.staff_simulation) out: for readers that act in the real world on the
  # window (the ship reminders, which message the person and spend their idempotency key). The ship page and Ships::Submit read it with the
  # simulated time in (a staff member sees it on a draft; sending is refused while it is there, StaffSimulation.blocks?).
  #
  # `hours_since_previous_ship_before_window` is the hours already counted toward the deflation gradient
  # before this window starts. The window is everything since the previous ship, so it is always 0 here; it is returned
  # so the value Coins::ApproveShip needs has one obvious owner.
  #
  # Whole local dates are the unit, with ONE exception: the previous ship's last date. A ship freezes that date's seconds when it is submitted, and the ledger
  # is append-only, so any row of that date RECORDED after the ship was submitted (the player kept coding that evening, or a sync caught up later) is
  # not in the frozen snapshot: it belongs to the next window. The cut is the latest `submitted_at` among the counting ships that end on that date for the
  # name, compared with the row's `recorded_at` (instants, so time zones do not matter; the date itself is the frozen local date on the row). Rows recorded
  # before that moment are on a ship already, so no second is on two ships. The next ship then starts on that same date (Ship#first_on_project? breaks the tie).
  module Window
    Result = Data.define(:seconds, :start_date, :end_date, :hours_since_previous_ship_before_window, :seconds_by_date,
                         :hackatime_projects, :first_ship) do
      def empty? = seconds.zero?
      def hours = seconds / 3600.0
    end

    module_function

    # The first local date whose time counts on a project: the person's first counted date, or the program's project time cutoff
    # (ships.project_time_from) when that is later.
    def first_date(user, config: Ships::Config.current)
      [ Hours::Days.first_counted_date(user), config.project_time_from ].compact.max
    end

    # `floors` ({ name => first counted date }) and `ranges` ({ name => [date ranges] }) stand in for the stored ones when given ({} for none): a read-only "what would be
    # left" (Ships::ShippedElsewhere compares a window with and without them).
    def call(project, config: Ships::Config.current, simulated: true, floors: nil, ranges: nil)
      names = project.hackatime_links.order(:hackatime_project).pluck(:hackatime_project)
      return build({}, names, !Ship.window_taken.where(project_id: project.id).exists?) if names.empty?

      ships = relevant_ships(project)
      by_date = entries(project, names, config, simulated, ships, floors: floors, ranges: ranges).group(:local_date).sum(:seconds).select { |_, seconds| seconds.positive? }.sort.to_h
      build(by_date, names, ships.none? { |ship| ship.project_id == project.id && ship.counting })
    end

    # The window's coded time that the ledger recorded after `time` (the sync that credited it, HourEntry#recorded_at), in seconds. The whole window when
    # `time` is nil. This is how long the player has coded since a commit, an "I've committed" press or the like (the dashboard's uncommitted time).
    #
    # The ledger holds day totals and the time of the sync that credited them, never when in the day the coding happened. So a sync that lands AFTER `time`
    # can credit coding from BEFORE it (the player coded, committed, and the sync only caught up later). Time can only have been coded after `time` if the
    # clock has run since, so each entry counts at most as many seconds as passed between `time` and the sync that recorded it: a sync a minute after the
    # commit adds at most a minute, however much it credits. An entry from a later sync (which only covers the time since the sync before it) is never cut.
    def seconds_after(project, time, config: Ships::Config.current, simulated: true)
      names = project.hackatime_links.pluck(:hackatime_project)
      return 0 if names.empty?

      scope = entries(project, names, config, simulated)
      return [ scope.sum(:seconds), 0 ].max unless time

      scope = scope.where("hour_entries.recorded_at > ?", time)
      elapsed = ActiveRecord::Base.sanitize_sql_array([ "GREATEST(EXTRACT(EPOCH FROM (hour_entries.recorded_at - ?::timestamptz)), 0)", time ])
      [ scope.sum(Arel.sql("LEAST(hour_entries.seconds, #{elapsed})")).to_i, 0 ].max
    end

    # Where in the window each of `times` falls, in coded seconds from the window's start: the window's total minus what `seconds_after` says was coded after that
    # time (the same cut of each sync's credit, so a commit lands where "since that commit" would have started counting). One read of the ledger rows for all of
    # them, however many times there are (seconds_after reads once per time). A time before the window's coding is 0, a time after it is the whole window. The
    # answer is in the order of `times`. `names:` is the linked Hackatime names when the caller already has them (Result#hackatime_projects), which saves a read.
    def positions(project, times, names: nil, config: Ships::Config.current, simulated: true)
      times = Array(times)
      return [] if times.empty?

      names ||= project.hackatime_links.pluck(:hackatime_project)
      return times.map { 0 } if names.empty?

      rows = entries(project, names, config, simulated).pluck(:recorded_at, :seconds)
      total = [ rows.sum { |_, seconds| seconds }, 0 ].max
      times.map do |time|
        after = rows.sum { |recorded_at, seconds| recorded_at > time ? [ seconds, recorded_at - time ].min : 0 }
        (total - [ after, 0 ].max).clamp(0, total).to_i
      end
    end

    # The ledger rows inside the window: for each linked name, the rows no counting ship owns (see "Who owns a row" below), never before the first counted date.
    def entries(project, names, config, simulated, ships = nil, floors: nil, ranges: nil, recorded_until: nil)
      ships ||= relevant_ships(project)
      floors ||= HackatimeNameFloor.counts_from(project.user_id, names) # another program already counted a name up to a date (flag double_claim_floor)
      ranges ||= HackatimeNameRange.ranges_for(project.user_id, names) # ... or on some days of it (flag trim_shipped_elsewhere)
      rows = HourEntry.where(user_id: project.user_id, local_date: first_date(project.user, config: config)..)
      rows = rows.where("hour_entries.recorded_at <= ?", recorded_until) if recorded_until
      rows = rows.without_staff_simulation unless simulated
      owned = ownership(project, ships, names)
      names.map do |name|
        scope = rows.where(hackatime_project: name)
        scope = scope.where(local_date: floors[name]..) if floors[name]
        Array(ranges[name]).each { |days| scope = scope.where.not(local_date: days) }
        mine = ships.select { |ship| ship.names_for(project, names).include?(name) }
        counting = mine.select(&:counting)
        next scope if counting.empty?

        free_pieces(name, mine, counting, owned).map { |piece| piece.on(scope) }.reduce(:or)
      end.reduce(:or)
    end

    # The time `ship` held when it was submitted, as { local date => seconds }, worked out again from the ledger by the very rules `call` used: the same names, the
    # same ownership by the user's EARLIER ships, nothing recorded after the ship was submitted, and, when `floors` is given ({ name => first counted date }, {} for
    # none), those cutoffs. Used by Ships::DoubleClaimFloor, which only rewrites a waiting ship when this reproduces the numbers the ship was frozen with. A ship that
    # a cutoff already changed still counts with its ORIGINAL window for the ships after it (the ones on `ship_cutoff_changes`), because that is what they were
    # submitted against. Nil for a ship with no names or no submit time.
    def replay(ship, floors:, config: Ships::Config.current)
      names = Array(ship.hackatime_projects)
      return nil if names.empty? || ship.submitted_at.nil?

      ships = replay_ships(ship)
      entries(ship.project, names, config, true, ships, floors: floors, ranges: HackatimeNameRange.ranges_at(ship.user_id, names, at: ship.submitted_at), recorded_until: ship.submitted_at).group(:local_date).sum(:seconds).select { |_, seconds| seconds.positive? }.sort.to_h
    end

    # `relevant_ships` as it stood when `ship` was submitted: only the user's EARLIER ships, a ship a cutoff changed at its original dates.
    def replay_ships(ship)
      kept = "status IN ('submitted', 'approved', 'rejected') OR hours_spent OR (status IN ('changes_needed', 'withdrawn') AND boss_id IS NOT NULL)"
      changes = ShipCutoffChange.live.where(user_id: ship.user_id).index_by(&:ship_id)
      earlier = Ship.where(user_id: ship.user_id).where.not(id: ship.id).where("submitted_at < ?", ship.submitted_at)
      earlier.where(kept).or(earlier.where(id: changes.keys))
             .pluck(:id, :project_id, :hackatime_projects, :window_start_date, :window_end_date, :submitted_at, :status, :hours_spent, :daily_seconds)
             .map do |id, project_id, names, from, to, at, status, spent, daily|
        if (change = changes[id])
          Held.new(id: id, project_id: project_id, names: names, from: Date.iso8601(change.snapshot["window_start_date"]), to: Date.iso8601(change.snapshot["window_end_date"]),
                   at: at, counting: true, daily: change.snapshot["daily_seconds"] || {})
        else
          Held.new(id: id, project_id: project_id, names: names, from: from, to: to, at: at, counting: %w[submitted approved rejected].include?(status) || spent, daily: daily || {})
        end
      end
    end

    # WHO OWNS A ROW. A ship took the rows of its dates (first to last) that no ship holding its hours owned when it was sent, and on its last date only those recorded
    # at or before its own submit (a sync that lands later belongs to the next ship). A row no counting ship owns is free: every row after the last counting ship's last
    # date, the late rows of each ship's last date, and the rows of a ship that was sent back or withdrawn. So the hours of a released ship come back exactly once, also
    # when its dates are shared with ships sent before and after it, and no row is ever on two ships (see `ownership`).
    Piece = Data.define(:from, :to, :lo, :hi) do
      def covers?(date, recorded_at) = date.between?(from, to) && (lo.nil? || recorded_at > lo) && (hi.nil? || recorded_at <= hi)

      # Dates from..to, rows recorded after `lo` (nil: any) and at or before `hi` (nil: any).
      def on(scope)
        found = scope.where(local_date: from..to)
        found = found.where("hour_entries.recorded_at > ?", lo) if lo
        found = found.where("hour_entries.recorded_at <= ?", hi) if hi
        found
      end
    end
    FAR = Date.new(9999, 12, 31)

    # What one ship of the user's holds in a window's reading: [id, project id, Hackatime names, first date, last date, submitted at, counting?, frozen seconds a date].
    Held = Data.define(:id, :project_id, :names, :from, :to, :at, :counting, :daily) do
      # Its names: the ones frozen on it, or (saved before names were recorded) whatever is linked to its own project now.
      def names_for(project, linked) = names.empty? ? (project_id == project.id ? linked : []) : names
    end

    # The ships are walked in the order they were sent. Each one took the rows no ship still holding its hours owned at that moment, inside its dates, up to its own
    # submit on its last date. So a ship's region is its dates minus the regions of the earlier ships alive then. A ship still counting was alive for every later
    # ship; one sent back or withdrawn since may have been given back before or after a later ship was sent, which the later ship's frozen seconds a date settle (the
    # fewest alive that fit; none fitting: none alive, which can only make a ship own more, never put a row on two ships).
    UNSURE_LIMIT = 6
    EPOCH = Time.at(0).utc

    def ownership(project, ships, linked)
      owned = {}
      ledger = Ledger.new(project, ships, linked)
      ordered = ships.sort_by { |ship| [ ship.at || EPOCH, ship.id ] }
      ordered.each_with_index do |ship, index|
        names = ship.names_for(project, linked)
        next owned[ship.id] = {} if names.empty? || ship.from.nil? || ship.to.nil?

        around = ordered.first(index).select { |other| other.to && other.from && other.to >= ship.from && other.from <= ship.to && (other.names_for(project, linked) & names).any? }
        certain, unsure = around.partition(&:counting)
        owned[ship.id] = settle(ledger, ship, names, certain, unsure.last(UNSURE_LIMIT), owned)
      end
      owned
    end

    # The user's rows for the names in play, read once and only when a ship sent back or withdrawn makes it matter.
    class Ledger
      def initialize(project, ships, linked)
        @project = project
        @names = (linked + ships.flat_map(&:names)).uniq
        @ships = ships
      end

      def rows
        @rows ||= begin
          dates = @ships.filter_map(&:from) + @ships.filter_map(&:to)
          dates.empty? ? [] : HourEntry.where(user_id: @project.user_id, hackatime_project: @names, local_date: dates.min..dates.max).pluck(:hackatime_project, :local_date, :recorded_at, :seconds)
        end
      end
    end

    def region(ship, names, alive, owned)
      names.index_with do |name|
        base = if ship.from == ship.to then [ Piece.new(ship.from, ship.to, nil, ship.at) ]
        else [ Piece.new(ship.from, ship.from, nil, nil), (Piece.new(ship.from + 1, ship.to - 1, nil, nil) if ship.from + 1 <= ship.to - 1), Piece.new(ship.to, ship.to, nil, ship.at) ].compact
        end
        taken = alive.flat_map { |other| owned.fetch(other.id, {}).fetch(name, []) }
        base.flat_map { |piece| subtract_pieces(piece, taken) }
      end
    end

    def settle(ledger, ship, names, certain, unsure, owned)
      base = region(ship, names, certain, owned)
      # Only a released ship whose rows the ship could have taken makes a difference.
      unsure = unsure.select { |other| base.any? { |name, pieces| (taken = owned.fetch(other.id, {}).fetch(name, [])).any? && pieces.any? { |piece| subtract_pieces(piece, taken) != [ piece ] } } }
      return base if unsure.empty?

      (0..unsure.size).each do |size|
        unsure.combination(size) do |alive|
          candidate = region(ship, names, certain + alive, owned)
          return candidate if matches_frozen?(ledger, ship, candidate)
        end
      end
      base
    end

    # Whether the rows of `candidate` add up, date by date, to the seconds the ship froze.
    def matches_frozen?(ledger, ship, candidate)
      found = Hash.new(0)
      ledger.rows.each do |name, date, recorded_at, seconds|
        found[date.iso8601] += seconds if candidate.fetch(name, []).any? { |piece| piece.covers?(date, recorded_at) }
      end
      found.select { |_, seconds| seconds != 0 } == ship.daily.select { |_, seconds| seconds.to_i != 0 }.transform_values(&:to_i)
    end

    def free_pieces(name, mine, counting, owned)
      held = counting.flat_map { |ship| owned.fetch(ship.id, {}).fetch(name, []) }
      last = counting.map(&:to).max
      tails = mine.filter_map { |ship| Piece.new(ship.to, ship.to, ship.at, nil) if ship.at && ship.to }
      released = mine.reject(&:counting).flat_map { |ship| owned.fetch(ship.id, {}).fetch(name, []) }
      (tails + released).flat_map { |piece| subtract_pieces(piece, held) } + [ Piece.new(last + 1, FAR, nil, nil) ]
    end

    # One read of the user's ships that matter to a window: the counting ones (Ship.window_taken) and the ones that gave their window back after being
    # sent (changes needed, or withdrawn).
    def relevant_ships(project)
      Ship.where(user_id: project.user_id).where("status IN ('submitted', 'approved', 'rejected') OR hours_spent OR (status IN ('changes_needed', 'withdrawn') AND boss_id IS NOT NULL)")
          .pluck(:id, :project_id, :hackatime_projects, :window_start_date, :window_end_date, :submitted_at, :status, :hours_spent, :daily_seconds)
          .map { |id, project_id, names, from, to, at, status, spent, daily| Held.new(id: id, project_id: project_id, names: names, from: from, to: to, at: at, counting: %w[submitted approved rejected].include?(status) || spent, daily: daily || {}) }
    end

    # The parts of `piece` that none of `others` owns.
    def subtract_pieces(piece, others) = others.reduce([ piece ]) { |parts, other| parts.flat_map { |part| minus(part, other) } }

    def minus(part, other)
      from = [ part.from, other.from ].max
      to = [ part.to, other.to ].min
      return [ part ] if from > to

      out = []
      out << Piece.new(part.from, from - 1, part.lo, part.hi) if part.from < from
      out << Piece.new(to + 1, part.to, part.lo, part.hi) if to < part.to
      # On the shared dates: the rows of `part` outside (other.lo, other.hi].
      if other.lo && (part.lo.nil? || part.lo < other.lo)
        up = [ part.hi, other.lo ].compact.min
        out << Piece.new(from, to, part.lo, up) if part.lo.nil? || part.lo < up
      end
      if other.hi && (part.hi.nil? || part.hi > other.hi)
        down = [ part.lo, other.hi ].compact.max
        out << Piece.new(from, to, down, part.hi) if part.hi.nil? || down < part.hi
      end
      out
    end

    def build(by_date, names, first_ship)
      Result.new(seconds: by_date.values.sum, start_date: by_date.keys.first, end_date: by_date.keys.last,
                 hours_since_previous_ship_before_window: 0, seconds_by_date: by_date.freeze, hackatime_projects: names.freeze,
                 first_ship: first_ship) # no ship of this project counts yet: its coin deflation starts later
    end
    private_class_method :entries, :replay_ships, :ownership, :region, :settle, :matches_frozen?, :free_pieces, :relevant_ships, :subtract_pieces, :minus, :build
  end
end
