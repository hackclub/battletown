module Dashboard
  # The one decision of what a player should do next: link, commit, ship, fix and so on. The dashboard (Dashboard::Stage) and any background job read the same
  # answer, so they can never disagree. It is a plain function of numbers: no Hackatime call, no GitHub call, no database read (the loader below is the only
  # part that reads, and it never calls Hackatime).
  #
  # The cascade, first match wins (the words and buttons for each step live in Dashboard::Stage and the views):
  #
  #   :link / :guide   nothing linked (:link when Hackatime has a project they could link, else :guide)
  #   :rejected        the latest ship was rejected
  #   :closed          the program is over and the project has no ship to fix (Ships::Deadline): nothing to ship
  #   :fix             the latest ship needs changes
  #   :open_ship       the project has a ship open
  #   :commit_and_ship / :ship   the ship window is over LONG_WINDOW, or today's goal is met and the window has coding; :commit_and_ship when something is uncommitted
  #   :done            goal met, nothing uncommitted, nothing to ship
  #   :commit          uncommitted time is over an hour
  #   :keep_working    otherwise
  #
  # The redesigned dashboard (flag `dashboard_v2`) asks for `mode: :v2`, a shorter cascade with no commit step (commits are found by themselves and shown as marks on the
  # bar) and no goal-met ship: link / guide, rejected, fix, open_ship as above, then :ship only once the window has reached LONG_WINDOW (at it, not over it), else
  # :keep_working. Nothing in v2 asks for the uncommitted time, so it never asks GitHub. The default mode is the one above, which the background jobs read.
  module NextStep
    HOUR = 3600

    # The coding since the last ship that makes the player ship soon (4.5 hours: before the deflation threshold's 6 hours, with a commit to make first).
    LONG_WINDOW = 4.5 * HOUR

    # The steps that depend on the uncommitted time. The rest are decided without it.
    COMMIT_DEPENDENT = %i[commit_and_ship ship done commit keep_working].freeze

    # `step` plus the numbers behind it. `commit_known` is false when GitHub could not be asked: `uncommitted_seconds` is 0 then only because nothing is known.
    Result = Data.define(:step, :window_seconds, :uncommitted_seconds, :goal_seconds, :today_seconds, :commit_known) do
      # False when the step rests on a guess (the uncommitted time was unknown). A job that messages a player acts only on a certain result.
      def certain? = commit_known || !COMMIT_DEPENDENT.include?(step)

      def goal_met? = today_seconds >= goal_seconds

      def commit_due? = %i[commit commit_and_ship].include?(step)

      def ship_due? = %i[ship commit_and_ship].include?(step)
    end

    module_function

    # `readiness` is the project panel's (:no_link, :no_hours, :ready, :ship_open, :rejected, :closed), nil with no project. `ship_status` is the status of the ship the step is
    # about ("rejected", "changes_needed", "draft", ...), or nil. `linkable` says whether Hackatime has a project they could link: a true/false, or a callable that is
    # only called when nothing is linked (so a caller can leave an expensive answer unasked). `uncommitted_seconds` may be a callable too, asked only when the cascade
    # reaches a rule that needs it (the dashboard's GitHub question is not made for a player whose ship needs changes); the result then holds 0 for a step that never asked.
    def call(readiness:, ship_status:, window_seconds:, uncommitted_seconds:, goal_seconds:, today_seconds:, linkable: false, commit_known: true, mode: :v1)
      asked = nil
      uncommitted = -> { asked ||= (uncommitted_seconds.respond_to?(:call) ? uncommitted_seconds.call : uncommitted_seconds) }
      step = if mode == :v2
        decide_v2(readiness, ship_status, window_seconds.to_f, linkable)
      else
        decide(readiness, ship_status, window_seconds.to_f, uncommitted, goal_seconds, today_seconds, linkable)
      end
      Result.new(step: step, window_seconds: window_seconds, uncommitted_seconds: asked || 0, goal_seconds: goal_seconds, today_seconds: today_seconds, commit_known: commit_known)
    end

    # The next step for a player right now, for a job: read from the database and, when a commit could be due, asked of GitHub once (Github::Commits, cached for a
    # minute, with tight timeouts). No Hackatime call is ever made: a player with nothing linked is :guide. `commit_known` is false when GitHub did not answer, and then
    # `certain?` is false for any step that needs the uncommitted time. `fresh:` skips the one-minute cache.
    def for_user(user, now: Time.current, fresh: false)
      presenter = Dashboard::Presenter.new(user: user, now: now)
      project = presenter.project
      progress = Dashboard::CommitProgress.load(user: user, project: user.active_project, window_seconds: project&.window_seconds.to_i, now: now, fresh: fresh, quick: true)
      today = presenter.today
      call(readiness: project&.readiness, ship_status: project&.ship&.status, window_seconds: project&.window_seconds.to_i,
           uncommitted_seconds: progress.uncommitted_seconds, goal_seconds: today.goal_minutes * 60, today_seconds: today.seconds, commit_known: progress.known)
    end

    # The first rules, shared by both cascades (a change to them is made once): link / guide, rejected, closed, fix, open_ship. nil when none applies.
    def blocker(readiness, ship_status, linkable)
      if readiness.nil? || readiness == :no_link then (linkable.respond_to?(:call) ? linkable.call : linkable) ? :link : :guide
      elsif ship_status == "rejected" then :rejected
      elsif readiness == :closed then :closed
      elsif ship_status == "changes_needed" then :fix
      elsif readiness == :ship_open then :open_ship
      end
    end
    private_class_method :blocker

    def decide(readiness, ship_status, window, uncommitted_of, goal, today, linkable)
      goal_met = today >= goal
      if (step = blocker(readiness, ship_status, linkable)) then step
      elsif window > LONG_WINDOW then (uncommitted_of.call.positive? ? :commit_and_ship : :ship)
      elsif goal_met && window.positive? then (uncommitted_of.call.positive? ? :commit_and_ship : :ship)
      elsif goal_met && uncommitted_of.call.zero? then :done
      elsif uncommitted_of.call > HOUR then :commit
      else :keep_working
      end
    end
    private_class_method :decide

    # The v2 cascade (see the top of the file): the same first four rules, then the ship at the mark, else keep working. `commit_known` stays true: no step here rests on a guess.
    def decide_v2(readiness, ship_status, window, linkable)
      if (step = blocker(readiness, ship_status, linkable)) then step
      elsif window >= LONG_WINDOW then :ship
      else :keep_working
      end
    end
    private_class_method :decide_v2
  end
end
