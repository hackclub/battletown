module Dashboard
  # The bar on the redesigned stage: the active project's coding TODAY (the player's own local date, Presenter#today_date; the part of the ship window, Ships::Window, coded
  # today, simulated staff time included like the window itself) against the ship mark, with the marks along it. Earlier days of the window never fill it.
  # The scale runs from nothing to the ship mark (NextStep::LONG_WINDOW, 4h 30m, the one constant the ship step uses too); past the mark the fill stops at the end and
  # `now_text` still says the real time. The ship mark itself is :due on the whole window (not just today), the same test as the ship button (NextStep), so the button
  # and the mark never disagree.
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
  #   * The ship mark sits where the WINDOW reaches 4h 30m, on today's bar: the time already coded before today (`earlier`) is taken off, so a player with 2h 30m from earlier days
  #     sees it at 2h of today. With nothing earlier it is at the end (4h 30m), as before; with 4h 30m or more earlier it is at the start and :due. Its sub line is the time
  #     of today it stands at. The streak and commit marks that are less than CLEARANCE before it, or past it, are left out. It is :due once the window has reached 4h 30m.
  #
  # GitHub is asked once, for the commits since the start of the window's first day (a start that stays put, so Github::Commits' one-minute cache is hit across page loads), and the
  # ledger once more when there are commits. Neither grows with the number of days or ships.
  class ShipBar < Data.define(:project_name, :seconds, :ship_at_seconds, :fill_percent, :now_text, :marks, :commits_state, :commits_status, :connect_step)
    # `key` is :streak, :commit or :ship, `state` :pending, :done, :due or :missed (a commit mark whose hour passed with no commit, and a later mark has been reached), `percent` the place on the bar (0 to 100), `sub` the small line under the label ("1h", "15m · +6.7%").
    Mark = Data.define(:key, :at_seconds, :percent, :label, :sub, :state) do
      # Where the label stands against its tick, so it stays inside the bar wherever the ship mark is: :start near the left end, :end near the right, else :center.
      def align = percent >= 85 ? :end : (percent <= 15 ? :start : :center)
    end

    # A mark needs this much room before the ship mark to keep its own label: nearer than that the labels would touch, so the mark is left out (the ship includes
    # the commit; the streak has its chip and the day's strip).
    CLEARANCE = 45 * 60

    COMMIT_HOURS = [ 1, 2, 3 ].freeze
    HOUR = 3600

    def self.for(presenter)
      project = presenter.project
      return unless project

      ship_at = Dashboard::NextStep::LONG_WINDOW.to_i
      seconds = project.window_today_seconds
      status, commits = commits_for(presenter, project)
      known = status == :ok
      new(project_name: project.name, seconds: seconds, ship_at_seconds: ship_at, fill_percent: percent(seconds, ship_at), now_text: duration_text(seconds),
          marks: marks(presenter, project, seconds, ship_at, known ? commit_hours_with_commit(presenter, project, commits) : nil), commits_state: known ? :ok : :unknown,
          commits_status: status, connect_step: { no_connection: :connect_github, no_repo: :pick_repo }[status])
    end

    # "15m", "1h", "4h 30m", "2h 05m": whole minutes, rounded down.
    def self.duration_text(seconds) = Dashboard::Duration.compact(seconds, pad: true)

    def self.percent(part, whole) = [ part * 100.0 / whole, 100.0 ].min.round(2)

    # [status, commits] as Github::Commits sees them, or a status of our own when nothing is asked: :opted_out ("I don't use GitHub") and :manual (a link to another git host).
    def self.commits_for(presenter, project)
      # GitHub is not asked for a ship that needs changes (NextStep), and the marks stay neutral. (Read from the project: the stage is built from this bar.)
      return [ :skipped, [] ] if project.readiness != :no_link && project.ship&.status == "changes_needed"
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
    def self.marks(presenter, project, seconds, ship_at, committed)
      quick = Game::Config.current.quick_seconds
      streak = Mark.new(key: :streak, at_seconds: quick, percent: percent(quick, ship_at), label: "Streak", state: presenter.today.quick_met ? :done : :pending,
                        sub: [ duration_text(quick), ("+#{Presenter.percent_text(presenter.active_bonus_bps)}" if presenter.active_bonus_bps.positive?) ].compact.join(" · "))
      latest_passed = COMMIT_HOURS.select { |hour| seconds >= hour * HOUR }.max
      commits = COMMIT_HOURS.map do |hour|
        state = if committed.nil? then :pending
        elsif committed.include?(hour) then :done
        elsif hour == latest_passed then :due
        elsif latest_passed && hour < latest_passed then :missed
        else :pending
        end
        Mark.new(key: :commit, at_seconds: hour * HOUR, percent: percent(hour * HOUR, ship_at), label: "Commit", sub: duration_text(hour * HOUR), state: state)
      end
      earlier = [ project.window_seconds - project.window_today_seconds, 0 ].max
      ship_point = [ ship_at - earlier, 0 ].max
      ship = Mark.new(key: :ship, at_seconds: ship_point, percent: percent(ship_point, ship_at), label: "Ship", sub: ship_point.zero? ? "now" : duration_text(ship_point),
                      state: project.window_seconds >= ship_at ? :due : :pending)
      # Nothing stands on or near the ship mark: with no earlier time (ship_point = ship_at) the commit at 4h would be none, and the 3h one is 90 minutes clear, so the usual bar is unchanged.
      [ streak, *commits, ship ].select { |mark| mark.key == :ship || mark.at_seconds <= ship_point - CLEARANCE }
    end

    private_class_method :commits_for, :commit_hours_with_commit, :marks
  end
end
