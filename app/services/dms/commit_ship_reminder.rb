module Dms
  # The commit and ship reminders, as DMs. One step that a later change adds to Dms::AfterSync (it runs after every Hackatime sync); nothing here is wired to a
  # job yet. It asks the dashboard's own decision (Dashboard::NextStep.for_user), so the DM and the dashboard can never disagree, and offers at most one message:
  #
  #   :ship or :commit_and_ship  -> "ship_reminder_dm" (ship wins over commit; when a commit is also due the copy says to commit first)
  #   :commit                    -> "commit_reminder"
  #   any other step             -> nothing
  #
  # A result that is not `certain?` (GitHub could not say what is uncommitted) sends nothing: a DM is never built on a guess.
  #
  # The commit DM goes only to players whose commits are not tracked automatically (automatic_commit_tracking?); the ship DM goes to everyone.
  #
  # What stops a repeat, besides each message's cooldown (6 hours for the commit one, 24 for the ship one, seeded on the DmMessage rows):
  #   commit  "commit:<project id>:<last counted ship id>:<last "I've committed" time>". The clock the dashboard reads (Dashboard::CommitProgress) restarts
  #           at the player's last "I've committed" press (CommitSkip) or at their last ship (a commit found on GitHub also restarts it, but those players get no commit DM). So the key changes only when
  #           one of those happens, and a new reminder is possible only after they commit (or ship) and then build up more than an hour again.
  #   ship    "ship:<project id>:<last counted ship id>". A ship window ends when a ship counts (Ship.window_taken), so it repeats only after a new ship.
  # A player who stays in one stretch for days gets one DM for it, however many syncs see it.
  #
  # Buttons: the commit DM's button opens the dashboard with the commit pop-up already open (/dashboard?commit=1); the ship DM's opens the ship form.
  # Both are link buttons, sent as tracked /m/:token links by the engine.
  module CommitShipReminder
    COMMIT_KEY = "commit_reminder".freeze
    SHIP_KEY = "ship_reminder_dm".freeze

    module_function

    # The DmSend (see Dms::Engine.offer), or nil when nothing was offered.
    def call(user, now: Time.current)
      result = Dashboard::NextStep.for_user(user, now: now)
      return nil unless result.certain?

      key = if result.ship_due? then SHIP_KEY elsif result.step == :commit then COMMIT_KEY end
      return nil unless key

      project = user.active_project
      return nil unless project
      return nil if key == COMMIT_KEY && automatic_commit_tracking?(user, project, now)

      offer(user, project, result, key, now)
    end

    # True while the new ship reminder is switched on: it replaces the old hours-based one (Notifications::ShipReminders), so the two never both DM.
    def replaces_old_ship_reminder? = DmMessage.exists?(key: SHIP_KEY, enabled: true)

    # "Automatic commit tracking is set up": the player has not opted out of GitHub, has a working GitHub connection, and the active project links to a GitHub
    # repository that Github::Commits can read (status :ok, or :error for a passing GitHub outage). Then the dashboard finds their commits itself and the
    # commit pop-up ticks the step off for them, so a DM asking them to commit is noise. A player with no connection, a connection that needs reconnecting,
    # no repository link, a private repository GitHub answers 404 for, another git host, or "I don't use GitHub" has no tracking and does get the DM.
    def automatic_commit_tracking?(user, project, now = Time.current)
      return false if user.github_opted_out?

      lookup = Github::Commits.since(user: user, project: project, from: now - Dashboard::CommitProgress::LOOKBACK, quick: true)
      %i[ok error].include?(lookup.status)
    end

    def offer(user, project, result, key, now)
      last_ship = Ship.window_taken.where(user_id: user.id).maximum(:id).to_i
      subject = key == SHIP_KEY ? "ship:#{project.id}:#{last_ship}" : "commit:#{project.id}:#{last_ship}:#{commit_boundary(user, project)}"
      Engine.offer(user: user, key: key, subject_key: subject, vars: vars(user, project, result), buttons_vars: links(project), now: now)
    end
    private_class_method :offer

    # When the player last pressed "I've committed" on the project (epoch seconds), 0 when never. The only commit time a commit DM can key on: a player whose
    # commits are found on GitHub never gets this DM (see automatic_commit_tracking?).
    def commit_boundary(user, project)
      CommitSkip.last_at(user_id: user.id, project_id: project.id)&.to_i.to_i
    end
    private_class_method :commit_boundary

    def vars(user, project, result)
      prize = (Prize.find(user.prize_key)&.name if user.prize_key.present?)
      {
        project: project.display_name,
        uncommitted_text: Dashboard::Duration.human(result.uncommitted_seconds),
        uncommitted_hours: Notifications::Message.hours_text(result.uncommitted_seconds),
        window_text: Dashboard::Duration.human(result.window_seconds),
        window_hours: Notifications::Message.hours_text(result.window_seconds),
        prize: prize.to_s,
        prize_note: prize ? " That brings you closer to your *#{prize}*." : "",
        commit_note: result.commit_due? ? " Commit your latest work first." : ""
      }
    end
    private_class_method :vars

    def links(project)
      { commit_url: Notifications::Links.dashboard_commit, dashboard_url: Notifications::Links.dashboard, ship_url: Notifications::Links.ship_form(project.id) }
    end
    private_class_method :links
  end
end
