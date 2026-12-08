module Dashboard
  # What the top of the dashboard says to do next: one headline (said in words for assistive tech) and the ship button's state.
  # The numbers come from the game config and the active project, nothing here is stored:
  #
  #   * Before the first commit mark it is the coding time until the next commit.
  #   * A commit mark reached and not satisfied is the one next step, "Time to commit" (cta :commit), ahead of ship, continue and view (only a
  #     ship sent back for changes comes first). Mark k, at k hours of coding, is satisfied when the player has at least k commits today (their local
  #     day, on the active project's repo, found through their GitHub connection) or skipped mark k today. With no connection no commit is found, so the row
  #     stays until they connect or skip. (Dashboard::CommitProgress; switched off, a game with no GitHub app, nothing is ever due.)
  #   * Otherwise it is the project's coding time since its last ship toward the minimum to ship.
  #   * The loop is: code to a commit mark, commit, repeat to the daily goal, then commit and ship. The goal is itself a commit mark (the last one, number
  #     ceil(goal in hours)), so at the goal the row reads "Commit and ship <project>" and opens the same commit pop-up until that commit is found or skipped.
  #   * The ship button shows only once today's daily goal is met, the project can ship and no commit is due (the goal's own included). Short of the goal a
  #     project that can ship still shows the goal bar and the time to go. A goal met on a project that cannot ship yet (a goal under the ship minimum)
  #     still needs its commit, then keeps the "until you can ship" wording.
  #
  # With no linked Hackatime project the first step is "Follow a guide or start coding"; once Hackatime has seen a project of
  # theirs it is "Link your Hackatime project" (linking makes the project when there is none).
  #
  # The goal bar's ticks (`ticks`) sit at every full hour below the player's daily goal (a commit each) and at the goal, which is
  # where the player ships. The goal's tick is always "commit + ship": its commit is due first, then the ship. A commit
  # tick is done once its mark is reached and satisfied. The daily goal is the player's pace.
  # `streak_tick` is the 15-minute streak's mark on the same bar.
  class Stage
    Tick = Data.define(:key, :percent, :label, :short_label, :done)

    # `commit_mark` is the number of the commit mark that is due now (nil when none is): what "Skip for now" skips.
    # `cta` is :fix (the latest ship was sent back and not reshipped), :commit (a commit mark is due), :ship, :continue, :view, :guide, :link, or :wait (not ready: a disabled button).
    View = Data.define(:phase, :headline, :cta, :cta_label, :reason, :ticks, :streak_tick, :commit_mark)

    def self.for(presenter) = new(presenter).view

    def initialize(presenter)
      @presenter = presenter
    end

    def view
      View.new(phase: phase, headline: headline, cta: cta, cta_label: cta_label, reason: reason, ticks: ticks, streak_tick: streak_tick, commit_mark: due_mark)
    end

    private

    attr_reader :presenter

    def today = presenter.today

    def project = presenter.project

    def config = Game::Config.current

    HOUR = 3600

    # The daily goal the bar shows: the pace they chose, else the game's goal (the same number Presenter#build_today uses).
    def goal_seconds = today.goal_minutes * 60

    # The first commit mark: the first full hour, or the goal itself when the goal is an hour or less.
    def commit_seconds = [ goal_seconds, HOUR ].min

    def seconds = today.seconds

    def commits = presenter.commit_progress

    # The commit marks: [k, seconds] for each full hour below the goal, then the goal itself, which counts as mark ceil(goal in hours): a 2 hour goal
    # needs 2 commits (one at 1h, one at 2h), a 90 minute goal 2 (one at 1h, one at 90m), a goal of an hour or less 1. The goal's mark is the last.
    def commit_marks
      hours = (HOUR...goal_seconds).step(HOUR).map.with_index(1) { |at, k| [ k, at ] }
      hours + [ [ (goal_seconds / HOUR.to_f).ceil, goal_seconds ] ]
    end

    def goal_mark = commit_marks.last.first

    # The first mark reached and not satisfied, or nil. Only for a project that counts (something to commit to).
    def due_mark
      return if nothing_linked?

      commit_marks.find { |k, at| seconds >= at && !commits.satisfied?(k) }&.first
    end

    def commit_due? = !due_mark.nil?

    # Today's goal reached, a project that can ship, and no commit due: the one case the ship button shows.
    def ship_ready? = project&.can_ship && seconds >= goal_seconds && !commit_due?

    def phase
      return :ship if ship_ready?
      return :commit if seconds < commit_seconds
      return :goal_ahead if project&.can_ship && !commit_due?

      :ship_prep
    end

    # A full stop, unless the text already ends in the ellipsis of a project name cut short ("A tool that automates…").
    def sentence(text) = text.end_with?("…") ? text : "#{text}."

    def to_go(remaining) = Dashboard::Presenter.minutes_text([ (remaining / 60.0).ceil, 1 ].max)

    def headline
      return "Your ship needs changes." if cta == :fix
      return no_project_headline if first_step?
      return "Time to commit your work to GitHub." if cta == :commit

      case phase
      when :goal_ahead then "About #{to_go(goal_seconds - seconds)} until you reach today's goal. Then you can ship #{project.name}."
      when :ship then sentence("You have enough coding time to ship #{project.name}")
      when :commit then "You have about #{to_go(commit_seconds - seconds)} until your next commit. What are you going to do?"
      else prep_headline
      end
    end

    def prep_headline
      return no_project_headline unless project

      case project.readiness
      when :no_link then no_project_headline
      when :no_hours then sentence("Code on #{project.name} to start toward your next ship")
      when :ship_open then "Your ship is in. Nice work."
      else "About #{to_go(ship_remaining)} until you can ship."
      end
    end

    def no_project_headline = linkable? ? "Link your Hackatime project to count toward a ship." : "Follow a guide or start coding."

    def linkable? = presenter.hackatime_project_to_link?

    # No project, or one with no Hackatime project linked: nothing counts yet.
    def nothing_linked? = project.nil? || project.readiness == :no_link

    def first_step? = nothing_linked? && !project&.can_ship

    def ship_remaining = [ Ships::Config.current.min_seconds - project.window_seconds, 0 ].max

    # The latest ship on the active project was rejected and nothing newer has been started: nothing is open, so the newest ship is the rejected one.
    def rejected? = project&.ship&.status == "rejected"

    def cta
      return :fix if rejected?
      return :commit if commit_due?
      return :ship if ship_ready?
      return (linkable? ? :link : :guide) if nothing_linked?

      case project.readiness
      when :ship_open then project.ship&.status == "draft" ? :continue : :view
      else :wait
      end
    end

    def cta_label
      case cta
      when :commit then due_mark == goal_mark && project&.can_ship ? "Commit and ship #{project.name}" : "Time to commit"
      when :ship then "Ship #{project.name}"
      when :fix then "Your ship needs changes"
      when :continue then "Continue your draft"
      when :view then "View your ship"
      when :guide then "Follow a guide"
      when :link then "Link your Hackatime project"
      else "Ship"
      end
    end

    # Said under the button when it is not a live ship button, so a disabled button always explains itself. Short on purpose.
    def reason
      return unless project
      return if first_step? || rejected?

      case project.readiness
      when :no_hours then "No coding on this project yet."
      when :too_few then "#{Dashboard::Presenter.minutes_text((ship_remaining / 60.0).ceil)} of coding to go."
      end
    end

    def ticks
      goal = goal_seconds
      list = commit_marks.reject { |_k, at| at >= goal }.map do |k, at|
        Tick.new(key: :commit, percent: percent(at, goal), label: "#{at / HOUR}h · commit", short_label: "#{at / HOUR}h", done: seconds >= at && commits.satisfied?(k))
      end
      list << Tick.new(key: :ship, percent: 100.0, label: "goal · commit + ship", short_label: "goal", done: seconds >= goal && commits.satisfied?(goal_mark))
    end

    # The 15-minute streak's mark on the same bar (streaks.quick_minutes, "15m"), done once today's streak day counts (it has reached the mark and the cooldown after the last counted day is over). Nil when the goal is no longer
    # than the mark (a 15-minute pace): the bar's end is the mark then.
    def streak_tick
      quick = config.quick_seconds
      return if quick >= goal_seconds

      Tick.new(key: :streak, percent: percent(quick, goal_seconds), label: "#{quick / 60}m", short_label: "#{quick / 60}m", done: today.quick_met)
    end

    def percent(part, whole) = (part * 100.0 / whole).round(2)
  end
end
