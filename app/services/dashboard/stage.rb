module Dashboard
  # What the top of the dashboard says to do next: one headline (said in words for assistive tech) and the one main button's state.
  # The numbers come from the game config and the active project, nothing here is stored. The button is the FIRST of these that matches:
  #
  #   0. Nothing linked: the guide or link step ("Follow a guide", "Link your Hackatime project").
  #   1. The latest ship was sent back, and nothing newer has been started: "Your ship needs changes" (:fix, with the reviewer's to-do list), or for a rejected one
  #      "Start your next project" (:rejected: the rejected ship stays reachable). It comes before every commit and ship step: fixing or reading it is the player's next action.
  #   1b. The active project has a ship open: "View your ship" (sent) or "Continue your draft" (a draft).
  #   2. The project's coding since its last ship is over 4.5 hours: with uncommitted time, "Commit and ship <project>" (it opens the commit pop-up); with none,
  #      "Ship <project>". (This keeps a player from drifting into the lower rate past the deflation threshold.)
  #   3. Today's daily goal is met: with uncommitted time, "Commit and ship <project>"; with none, "Ship <project>". (Only with something to ship.)
  #   4. Uncommitted time is over an hour: "Commit" (opens the same pop-up).
  #   5. Today's daily goal is met and there is nothing to ship (already shipped) and nothing uncommitted: "Done for the day." (a calm line, no button).
  #   6. Otherwise: keep working (the goal bar, no button).
  #
  # The dashboard prompts a ship only in rules 2 and 3. Shipping is possible at any time from the project's own page: there is no minimum length.
  # Uncommitted time (Dashboard::CommitProgress) is the coding on the active project since the last commit found on GitHub or the last "I've committed" press, or since
  # the last ship if that is later; ten minutes or less counts as none.
  #
  # With no linked Hackatime project the first step is "Follow a guide or start coding"; once Hackatime has seen a project of
  # theirs it is "Link your Hackatime project" (linking makes the project when there is none).
  #
  # The goal bar's one tick (`ticks`) sits at the player's daily goal, at the bar's end. `streak_tick` is the 15-minute streak's mark on the same bar.
  class Stage
    Tick = Data.define(:key, :percent, :label, :short_label, :done)

    # `cta` is :fix (the latest ship needed changes and was not reshipped), :rejected (the latest ship was rejected: the project can't be shipped again), :done (a calm "Done for the day.", no button), :commit (the pop-up: "Commit" or "Commit and ship <project>"), :ship, :continue, :view, :guide, :link, or :wait (keep working: no button).
    View = Data.define(:headline, :cta, :cta_label, :reason, :ticks, :streak_tick)

    def self.for(presenter) = new(presenter).view

    def initialize(presenter)
      @presenter = presenter
    end

    def view
      View.new(headline: headline, cta: cta, cta_label: cta_label, reason: reason, ticks: ticks, streak_tick: streak_tick)
    end

    private

    attr_reader :presenter

    def today = presenter.today

    def project = presenter.project

    def config = Game::Config.current

    HOUR = 3600

    # The coding since the last ship that makes the player ship soon (4.5 hours: before the deflation threshold's 6 hours, with a commit to make first).
    LONG_WINDOW = 4.5 * HOUR

    # The daily goal the bar shows: the pace they chose, else the game's goal (the same number Presenter#build_today uses).
    def goal_seconds = today.goal_minutes * 60

    def goal_met? = today.seconds >= goal_seconds

    def uncommitted = presenter.commit_progress.uncommitted_seconds

    def ship_open? = project&.readiness == :ship_open

    # No project, or one with no Hackatime project linked: nothing counts yet.
    def nothing_linked? = project.nil? || project.readiness == :no_link

    def first_step? = nothing_linked?

    # The latest ship on the active project was rejected (the project can't be shipped again), or sent back for changes (it can be fixed and shipped again), and nothing newer has been started.
    def rejected? = project&.ship&.status == "rejected"

    def changes_needed? = project&.ship&.status == "changes_needed"

    def linkable? = presenter.hackatime_project_to_link?

    # The cascade (see the top of this file). The first rule that matches is the answer; the rest are never asked.
    def step
      @step ||= if nothing_linked? then (linkable? ? :link : :guide)
      elsif rejected? then :rejected
      elsif changes_needed? then :fix
      elsif ship_open? then :open_ship
      elsif project.window_seconds > LONG_WINDOW then (uncommitted.positive? ? :commit_and_ship : :ship)
      elsif goal_met? && project.window_seconds.positive? then (uncommitted.positive? ? :commit_and_ship : :ship)
      elsif goal_met? && uncommitted.zero? then :done
      elsif uncommitted > HOUR then :commit
      else :keep_working
      end
    end

    def cta
      case step
      when :rejected then :rejected
      when :fix then :fix
      when :open_ship then project.ship&.status == "draft" ? :continue : :view
      when :link then :link
      when :guide then :guide
      when :commit, :commit_and_ship then :commit
      when :ship then :ship
      when :done then :done
      else :wait
      end
    end

    def commit_and_ship? = step == :commit_and_ship

    # A full stop, unless the text already ends in the ellipsis of a project name cut short ("A tool that automates…").
    def sentence(text) = text.end_with?("…") ? text : "#{text}."

    def to_go(remaining) = Dashboard::Presenter.minutes_text([ (remaining / 60.0).ceil, 1 ].max)

    def headline
      return "Your ship needs changes." if cta == :fix
      return "This project was rejected." if cta == :rejected
      return no_project_headline if first_step?

      case cta
      when :commit then presenter.manual_commit? ? "Time to commit your work." : "Time to commit your work to GitHub."
      when :ship then sentence("You have enough coding time to ship #{project.name}")
      when :continue, :view then "Your ship is in. Nice work."
      else wait_headline
      end
    end

    # Keep working (or done): the time to today's goal (and what it brings), or with the goal met and nothing coded to ship yet, the plain start of the next ship.
    def wait_headline
      return no_project_headline unless project
      unless goal_met?
        base = "About #{to_go(goal_seconds - today.seconds)} until you reach today's goal."
        return project.window_seconds.positive? ? "#{base} Then you can ship #{project.name}." : base
      end

      "Done for the day."
    end

    def no_project_headline = linkable? ? "Link your Hackatime project to count toward a ship." : "Follow a guide or start coding."

    def cta_label
      case cta
      when :commit then commit_and_ship? ? "Commit and ship #{project.name}" : "Commit"
      when :ship then "Ship #{project.window_text} on #{project.name}"
      when :fix then "Your ship needs changes"
      when :rejected then "Start your next project"
      when :continue then "Continue your draft"
      when :view then "View your ship"
      when :guide then "Follow a guide"
      when :link then "Link your Hackatime project"
      else "Ship"
      end
    end

    # Said under the step when there is nothing to ship yet.
    def reason
      return unless project
      return if first_step? || rejected? || changes_needed?

      "No coding on this project yet." if project.readiness == :no_hours
    end

    # The goal's tick, at the bar's end, done once today's goal is met.
    def ticks = [ Tick.new(key: :goal, percent: 100.0, label: "goal", short_label: "goal", done: goal_met?) ]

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
