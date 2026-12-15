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

    def call(project, config: Ships::Config.current, simulated: true)
      names = project.hackatime_links.order(:hackatime_project).pluck(:hackatime_project)
      return build({}, names, !Ship.window_taken.where(project_id: project.id).exists?) if names.empty?

      ships = relevant_ships(project)
      by_date = entries(project, names, config, simulated, ships).group(:local_date).sum(:seconds).select { |_, seconds| seconds.positive? }.sort.to_h
      build(by_date, names, ships.none? { |project_id, _, _, _, _, counting| project_id == project.id && counting })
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

    # The ledger rows inside the window: each linked name from the day after its last counting ship, never before the first counted date.
    def entries(project, names, config, simulated, ships = nil, floors: nil, recorded_until: nil)
      ships ||= relevant_ships(project)
      covered = covered_until(project, names, ships)
      holes = holes_in(names, ships)
      floors ||= HackatimeNameFloor.counts_from(project.user_id, names) # another program already counted a name up to a date (flag double_claim_floor)
      rows = HourEntry.where(user_id: project.user_id, local_date: first_date(project.user, config: config)..)
      rows = rows.where("hour_entries.recorded_at <= ?", recorded_until) if recorded_until
      rows = rows.without_staff_simulation unless simulated
      names.map do |name|
        scope = rows.where(hackatime_project: name)
        scope = scope.where(local_date: floors[name]..) if floors[name]
        next scope unless covered[name]

        # After the last counting ship, plus the dates of a ship that was sent back or withdrawn while a LATER ship was already sent (two ships can
        # wait at once): those hours are free again and belong to the next ship, though they are before that later ship's last date.
        after = (holes[name] || []).reduce(scope.where("local_date > ?", covered[name])) { |found, range| found.or(scope.where(local_date: range)) }
        # Plus the last covered date's rows recorded after that ship was submitted (see the note at the top).
        cut = submitted_cut(project, name, covered[name], ships)
        cut ? after.or(scope.where(local_date: covered[name]).where("hour_entries.recorded_at > ?", cut)) : after
      end.reduce(:or)
    end

    # The time `ship` held when it was submitted, as { local date => seconds }, worked out again from the ledger by the very rules `call` used: the same names, the
    # same coverage by the user's EARLIER ships (including the previous ship's last date, cut at its submit time), nothing recorded after the ship was submitted,
    # and, when `floors` is given ({ name => first counted date }, {} for none), those cutoffs. Used by Ships::DoubleClaimFloor, which only rewrites a waiting ship
    # when this reproduces the numbers the ship was frozen with. A ship that a cutoff already changed still counts with its ORIGINAL window for the ships after it
    # (the ones on `ship_cutoff_changes`), because that is what they were submitted against. Nil for a ship with no names or no submit time.
    def replay(ship, floors:, config: Ships::Config.current)
      names = Array(ship.hackatime_projects)
      return nil if names.empty? || ship.submitted_at.nil?

      ships = replay_ships(ship)
      entries(ship.project, names, config, true, ships, floors: floors, recorded_until: ship.submitted_at).group(:local_date).sum(:seconds).select { |_, seconds| seconds.positive? }.sort.to_h
    end

    # `relevant_ships` as it stood when `ship` was submitted: only the user's EARLIER ships, a ship a cutoff changed at its original dates.
    def replay_ships(ship)
      kept = "status IN ('submitted', 'approved', 'rejected') OR hours_spent OR (status IN ('changes_needed', 'withdrawn') AND boss_id IS NOT NULL)"
      changes = ShipCutoffChange.live.where(user_id: ship.user_id).index_by(&:ship_id)
      earlier = Ship.where(user_id: ship.user_id).where.not(id: ship.id).where("submitted_at < ?", ship.submitted_at)
      earlier.where(kept).or(earlier.where(id: changes.keys))
             .pluck(:id, :project_id, :hackatime_projects, :window_start_date, :window_end_date, :submitted_at, :status, :hours_spent)
             .map do |id, project_id, names, from, to, at, status, spent|
        if (change = changes[id])
          [ project_id, names, Date.iso8601(change.snapshot["window_start_date"]), Date.iso8601(change.snapshot["window_end_date"]), at, true ]
        else
          [ project_id, names, from, to, at, %w[submitted approved rejected].include?(status) || spent ]
        end
      end
    end

    # The moment the counting ships that end on `date` for `name` were last submitted: rows of that date recorded after it are in no ship. Nil when a ship
    # there has no submit time (nothing is then freed: the old whole-date rule).
    def submitted_cut(project, name, date, ships)
      ending = ships.select { |ship_project, ship_names, _from, to, _at, counting| counting && to == date && (ship_names.empty? ? ship_project == project.id : ship_names.include?(name)) }
      times = ending.map { |_, _, _, _, at, _| at }
      times.max if times.any? && times.none?(&:nil?)
    end

    # One read of the user's ships that matter to a window: the counting ones (Ship.window_taken) and the ones that gave their window back after being
    # sent (changes needed, or withdrawn), as [project id, Hackatime names, first date, last date, submitted at, counting?].
    def relevant_ships(project)
      Ship.where(user_id: project.user_id).where("status IN ('submitted', 'approved', 'rejected') OR hours_spent OR (status IN ('changes_needed', 'withdrawn') AND boss_id IS NOT NULL)")
          .pluck(:project_id, :hackatime_projects, :window_start_date, :window_end_date, :submitted_at, :status, :hours_spent)
          .map { |project_id, names, from, to, at, status, spent| [ project_id, names, from, to, at, %w[submitted approved rejected].include?(status) || spent ] }
    end

    # { name => the last local date a counting ship of this user already covers for it }; names never shipped are absent.
    def covered_until(project, names, ships)
      ships.select(&:last).each_with_object({}) do |(project_id, ship_names, _from, end_date, _at), covered|
        ship_names = names if ship_names.empty? && project_id == project.id # saved before names were recorded
        (ship_names & names).each { |name| covered[name] = [ covered[name], end_date ].compact.max }
      end
    end

    # { name => [date ranges] }: the dates of ships that gave their window back that no counting ship covers, and that lie before a counting ship's last
    # date (so "after the last date" would lose them). Only possible while a project holds two open ships; with one at a time a given-back window is
    # always after the last counting ship, and the result is empty.
    def holes_in(names, ships)
      released = ships.reject(&:last)
      return {} if released.empty?

      counting = ships.select(&:last)
      names.each_with_object({}) do |name, holes|
        mine = counting.select { |_, ship_names, _, _, _| ship_names.include?(name) }.map { |_, _, from, to, _, _| from..to }
        last = mine.map(&:end).max
        next unless last

        ranges = released.select { |_, ship_names, from, _, _, _| ship_names.include?(name) && from <= last }.flat_map { |_, _, from, to, _| subtract(from..to, mine) }
        holes[name] = ranges if ranges.any?
      end
    end

    # The parts of `range` that none of `others` covers.
    def subtract(range, others)
      others.sort_by(&:begin).reduce([ range ]) do |left, other|
        left.flat_map do |part|
          next [ part ] if other.end < part.begin || other.begin > part.end

          pieces = []
          pieces << (part.begin..(other.begin - 1)) if other.begin > part.begin
          pieces << ((other.end + 1)..part.end) if other.end < part.end
          pieces
        end
      end
    end

    def build(by_date, names, first_ship)
      Result.new(seconds: by_date.values.sum, start_date: by_date.keys.first, end_date: by_date.keys.last,
                 hours_since_previous_ship_before_window: 0, seconds_by_date: by_date.freeze, hackatime_projects: names.freeze,
                 first_ship: first_ship) # no ship of this project counts yet: its coin deflation starts later
    end
    private_class_method :entries, :replay_ships, :submitted_cut, :relevant_ships, :covered_until, :holes_in, :subtract, :build
  end
end
