module Dashboard
  # The bar on the redesigned stage: the active project's coding TODAY (the player's own local date, Presenter#today_date; the part of the ship window, Ships::Window, coded
  # today, simulated staff time included like the window itself) against the ship mark, with the marks along it. Earlier days of the window never fill it.
  # The scale runs from nothing to the player's daily goal for today (Presenter#today.goal_minutes, the pace they chose); the fill stops at the end once the goal is met and
  # `now_text` still says the real time. The last mark, "Daily goal", stands at the end and turns :done once today's coding reaches it. The ship mark sits where the WINDOW
  # reaches 4h 30m (NextStep::LONG_WINDOW, the constant the ship step uses too), and is :due on the whole window, the same test as the ship button (NextStep), so the button
  # and the mark never disagree. It is drawn only when that point falls on today's bar (at or before the goal).
  #
  #   * The streak mark sits at the streak's own minutes (game.yml streaks.quick_minutes, 15m) with today's bonus ("15m · +6.7%"). It is :done once TODAY's streak day counts
  #     (Presenter#today.quick_met, the cooldown after the last counted day included), not once the window has passed it: the window may be short while today is long (right
  #     after a ship), and the streak is about the day.
  #   * The commit marks sit at 1h, 2h and 3h. Commits are found by themselves (Github::Commits), never pressed. A commit's place is worked out from the ledger
  #     (Ships::Window.positions, less what the window held before today), which only knows when each sync credited time, so a mark can turn gold a sync late. A commit from
  #     an earlier day is on no mark. The marks mean "commit at this point", and a player reads them that way, so a commit made just after a mark is the one that answers it:
  #       - A commit before a mark fills that mark, even while the hour is still running (a commit at 40 minutes makes the 1h mark gold).
  #       - A commit after a mark has been passed fills the latest passed mark that has no commit yet, first, and does not also count for the hour it landed in. (Placed by hour
  #         alone, a commit 85 seconds after the 1h line fell in the second hour: the 1h mark stayed "due" all day and the 2h mark turned gold with 59 minutes still to run.)
  #       - A mark is :due while it is the latest one passed and still has no commit, and so only one mark is ever due. When coding reaches the next mark with the earlier one
  #         still empty, the earlier one becomes :missed (neutral, quiet, not a prompt) instead of staying due all day. A commit then goes to the due mark, never back to a missed one.
  #       - Else :pending. One commit fills one mark.
  #   * The marks are all :pending, never :due, while the commits cannot be seen (`commits_state` is :unknown: the ship needs changes (GitHub is not asked), no GitHub app, not connected, no repository, another git host,
  #     "I don't use GitHub", GitHub 404 or not answering). `connect_step` then says what would let them be seen: :connect_github (not connected) or :pick_repo (connected, no repository).
  #   * The ship mark sits at max(4h 30m - `earlier`, 0) of today, `earlier` being the window's time before today: 2h 30m earlier puts it at 2h; 4h 30m or more earlier, at the start
  #     and :due. Its sub line is the time of today it stands at. Past the goal's end it is not drawn (the Ship step still comes from NextStep).
  #   * Every mark that falls on the bar stays. Marks whose places on the bar are less than JOIN_PERCENT of its width apart (a distance on the screen, not in minutes: a 1h goal bar is short) would have labels that touch, so they become one mark with a joined label ("Ship · Commit",
  #     "Commit · Daily goal"), kept at the place of the most important of them (the goal's end, then the ship, then a commit, then the streak); its words for assistive tech still say each part.
  #
  # GitHub is asked once, for the commits since the start of the window's first day (a start that stays put, so Github::Commits' one-minute cache is hit across page loads), and the
  # ledger once more when there are commits. Neither grows with the number of days or ships.
  class ShipBar < Data.define(:project_name, :seconds, :goal_seconds, :fill_percent, :now_text, :marks, :commits_state, :commits_status, :connect_step)
    # `key` is :streak, :commit, :ship or :goal (a joined mark has the key of its most important part, and `parts` the marks it joins), `state` :pending, :done, :due or :missed (a commit mark whose hour passed with no commit, and a later mark has been reached), `percent` the place on the bar (0 to 100), `sub` the small line under the label ("1h", "15m · +6.7%").
    Mark = Data.define(:key, :at_seconds, :percent, :label, :sub, :state, :parts) do
      def initialize(parts: nil, **attributes) = super(parts: parts, **attributes)

      # Where the label stands against its tick, so it stays inside the bar wherever the ship mark is: :start near the left end, :end near the right, else :center.
      def align = percent >= 85 ? :end : (percent <= 15 ? :start : :center)
    end

    # Marks nearer than this share of the bar's width would have labels that touch (measured: a plain label is about 6% of the bar at 1100px, a joined one up to 14%; a phone's
    # bar is a third as wide, so 12% leaves its short labels clear): they are joined into one mark.
    JOIN_PERCENT = 12.0
    PRIORITY = %i[goal ship commit streak].freeze
    LABEL_ORDER = %i[streak ship commit goal].freeze # the order of joined labels at one place: "Ship · Commit", "Commit · Daily goal"

    COMMIT_HOURS = [ 1, 2, 3 ].freeze
    HOUR = 3600

    def self.for(presenter)
      project = presenter.project
      return unless project

      goal = goal_seconds(presenter)
      seconds = project.window_today_seconds
      status, commits = commits_for(presenter, project)
      known = status == :ok
      new(project_name: project.name, seconds: seconds, goal_seconds: goal, fill_percent: percent(seconds, goal), now_text: duration_text(seconds),
          marks: marks(presenter, project, seconds, goal, known ? commit_hours_with_commit(presenter, project, commits) : nil), commits_state: known ? :ok : :unknown,
          commits_status: status, connect_step: { no_connection: :connect_github, no_repo: :pick_repo }[status])
    end

    # "15m", "1h", "4h 30m", "2h 05m": whole minutes, rounded down.
    def self.duration_text(seconds) = Dashboard::Duration.compact(seconds, pad: true)

    # Today's goal in seconds. Never zero (it divides the bar): with no usable goal, the game's own.
    def self.goal_seconds(presenter)
      goal = presenter.today.goal_minutes.to_i * 60
      goal.positive? ? goal : [ Game::Config.current.goal_seconds, HOUR ].find(&:positive?)
    end

    def self.percent(part, whole) = [ part * 100.0 / whole, 100.0 ].min.round(2)

    # [status, commits] as Github::Commits sees them, or a status of our own when nothing is asked: :opted_out ("I don't use GitHub") and :manual (a link to another git host).
    def self.commits_for(presenter, project)
      # GitHub is not asked for a ship that needs changes (NextStep), and the marks stay neutral. (Read from the project: the stage is built from this bar.)
      return [ :skipped, [] ] if project.readiness != :no_link && project.ship&.fix_status == "changes_needed"
      return [ :opted_out, [] ] if presenter.user.github_opted_out?
      return [ :manual, [] ] if presenter.manual_commit?

      zone = Hours::Days.zone(presenter.user.time_zone)
      start = project.window_start || presenter.today_date
      from = zone.local(start.year, start.month, start.day).beginning_of_day
      fresh = presenter.fresh_commits?
      lookup = Github::Commits.since(user: presenter.user, project: presenter.active_project, from: from, fresh: fresh, quick: !fresh)
      [ lookup.status, lookup.commits ]
    end

    # The commit marks (1, 2 or 3) that a commit fills. Each commit has a place in today's coding (its place in the window, less the window's time from before today),
    # taken oldest first. `passed` is the number of marks that place is past (at most 3): a commit past a mark fills that mark if it is still empty (late, but it answers
    # the mark), else it fills the mark of the hour it landed in, as before.
    def self.commit_hours_with_commit(presenter, project, commits)
      return [] if commits.empty? || project.window_today_seconds.zero?

      times = commits.map { |commit| Time.zone.at(commit.fetch(:at)) }
      places = Ships::Window.positions(presenter.active_project, times, names: project.hackatime_names)
      before_today = project.window_seconds - project.window_today_seconds
      filled = []
      places.map { |place| place - before_today }.select(&:positive?).sort.each do |place|
        passed = [ (place / HOUR).floor, COMMIT_HOURS.last ].min
        hour = passed >= 1 && !filled.include?(passed) ? passed : (place / HOUR.to_f).ceil
        filled << hour if COMMIT_HOURS.include?(hour) && !filled.include?(hour)
      end
      filled
    end

    # `committed` is the commit hours with a commit, or nil while commits cannot be seen.
    def self.marks(presenter, project, seconds, goal, committed)
      quick = Game::Config.current.quick_seconds
      all = []
      all << Mark.new(key: :streak, at_seconds: quick, percent: percent(quick, goal), label: "Streak", state: presenter.today.quick_met ? :done : :pending,
                      sub: [ duration_text(quick), ("+#{Presenter.percent_text(presenter.active_bonus_bps)}" if presenter.active_bonus_bps.positive?) ].compact.join(" · "))
      latest_passed = COMMIT_HOURS.select { |hour| seconds >= hour * HOUR }.max
      COMMIT_HOURS.each do |hour|
        state = if committed.nil? then :pending
        elsif committed.include?(hour) then :done
        elsif hour == latest_passed then :due
        elsif latest_passed && hour < latest_passed then :missed
        else :pending
        end
        all << Mark.new(key: :commit, at_seconds: hour * HOUR, percent: percent(hour * HOUR, goal), label: "Commit", sub: duration_text(hour * HOUR), state: state)
      end
      ship_long = Dashboard::NextStep::LONG_WINDOW.to_i
      ship_point = [ ship_long - [ project.window_seconds - project.window_today_seconds, 0 ].max, 0 ].max
      all << Mark.new(key: :ship, at_seconds: ship_point, percent: percent(ship_point, goal), label: "Ship", sub: ship_point.zero? ? "now" : duration_text(ship_point),
                      state: project.window_seconds >= ship_long ? :due : :pending) if ship_point <= goal
      all << Mark.new(key: :goal, at_seconds: goal, percent: 100.0, label: "Daily goal", sub: duration_text(goal), state: seconds >= goal ? :done : :pending)
      join_close(all.select { |mark| mark.at_seconds <= goal }.sort_by { |mark| [ mark.at_seconds, LABEL_ORDER.index(mark.key) ] }, goal)
    end

    # Marks less than JOIN_PERCENT apart on the bar (chained) become one: the most important part's key, place and sub, the parts' labels in order of place, :due if any part is, else the state of the most important part.
    def self.join_close(sorted, goal)
      sorted.slice_when { |before, after| after.percent - before.percent >= JOIN_PERCENT }.map do |group|
        next group.first if group.one?

        lead = group.min_by { |mark| PRIORITY.index(mark.key) }
        state = group.any? { |mark| mark.state == :due } ? :due : lead.state
        Mark.new(key: lead.key, at_seconds: lead.at_seconds, percent: lead.percent, label: group.map(&:label).uniq.join(" · "), sub: lead.sub, state: state, parts: group)
      end
    end

    private_class_method :commits_for, :commit_hours_with_commit, :marks, :join_close
  end
end
