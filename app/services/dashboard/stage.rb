module Dashboard
  # What the top of the dashboard says to do next: one headline (said in words for assistive tech) and the ship button's state.
  # The numbers come from the game config and the active project, nothing here is stored:
  #
  #   * Before the commit mark (half of the daily goal) it is the coding time until the next commit.
  #   * After it, it is the project's coding time since its last ship toward the minimum to ship.
  #   * A project that can ship says so: the ship button is the whole message.
  #
  # With no linked Hackatime project the first step is "Follow a guide or start coding"; once Hackatime has seen a project of
  # theirs it is "Link your Hackatime project" (linking makes the project when there is none).
  #
  # "Commit" is a pacing mark for now (a nudge to commit once for every hour of coding); it is not checked against GitHub.
  # The goal bar's ticks (`ticks`) sit at every full hour below the player's daily goal (a commit each) and at the goal, which is
  # where the player ships. A goal of an hour or less has one tick at its end, "commit + ship". The daily goal is the player's pace.
  # `streak_tick` is the 15-minute streak's mark on the same bar.
  class Stage
    Tick = Data.define(:key, :percent, :label, :short_label, :done)

    # `cta` is :fix (the latest ship needed changes and was not reshipped), :rejected (the latest ship was rejected: the project can't be shipped again), :ship, :continue, :view, :guide, :link, or :wait (not ready: a disabled button).
    View = Data.define(:phase, :headline, :cta, :cta_label, :reason, :ticks, :streak_tick)

    def self.for(presenter) = new(presenter).view

    def initialize(presenter)
      @presenter = presenter
    end

    def view
      View.new(phase: phase, headline: headline, cta: cta, cta_label: cta_label, reason: reason, ticks: ticks, streak_tick: streak_tick)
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

    def phase
      return :ship if project&.can_ship
      return :commit if seconds < commit_seconds

      :ship_prep
    end

    # A full stop, unless the text already ends in the ellipsis of a project name cut short ("A tool that automates…").
    def sentence(text) = text.end_with?("…") ? text : "#{text}."

    def to_go(remaining) = Dashboard::Presenter.minutes_text([ (remaining / 60.0).ceil, 1 ].max)

    def headline
      return "Your ship needs changes." if cta == :fix
      return "This project was rejected." if cta == :rejected
      return no_project_headline if first_step?

      case phase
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

    # The latest ship needs changes (Ships::RequestChanges) and nothing newer has been started: it can be fixed and shipped again.
    def changes_needed? = project&.ship&.status == "changes_needed"

    def cta
      return :rejected if rejected?
      return :fix if changes_needed?
      return :ship if project&.can_ship
      return (linkable? ? :link : :guide) if nothing_linked?

      case project.readiness
      when :ship_open then project.ship&.status == "draft" ? :continue : :view
      else :wait
      end
    end

    def cta_label
      case cta
      when :ship then "Ship #{project.name}"
      when :fix then "Your ship needs changes"
      when :rejected then "This project was rejected"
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
      return if first_step? || rejected? || changes_needed?

      case project.readiness
      when :no_hours then "No coding on this project yet."
      when :too_few then "#{Dashboard::Presenter.minutes_text((ship_remaining / 60.0).ceil)} of coding to go."
      end
    end

    def ticks
      goal = goal_seconds
      hours = (HOUR...goal).step(HOUR).to_a
      marks = hours.map do |at|
        Tick.new(key: :commit, percent: percent(at, goal), label: "#{at / HOUR}h · commit", short_label: "#{at / HOUR}h", done: seconds >= at)
      end
      marks << if hours.empty?
        Tick.new(key: :ship, percent: 100.0, label: "goal · commit + ship", short_label: "goal", done: seconds >= goal)
      else
        Tick.new(key: :ship, percent: 100.0, label: "goal · ship", short_label: "goal", done: seconds >= goal)
      end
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
