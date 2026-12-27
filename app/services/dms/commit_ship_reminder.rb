module Dms
  # The commit reminder as a pacing candidate (Dms::Pacing::Candidates), plus the values and links the ship ladder (Dms::Pacing::ShipLadder) shares with it. It asks the
  # dashboard's own decision (Dashboard::NextStep.for_user), so the DM and the dashboard can never disagree. A result that is not `certain?` (GitHub could not say what
  # is uncommitted) is never acted on: a DM is never built on a guess.
  #
  # The commit message is sent once per "uncommitted run": when the uncommitted coding reaches 60 minutes (150 when GitHub finds the player's commits itself, because
  # those players commit on their own, and then only when GitHub is not keeping up). More uncommitted time after that edits the same message (Dms::Pacing::Living);
  # it is never a second DM. What identifies the run:
  #   "commit:<project id>:<last counted ship id>:<last "I've committed" time>". The clock the dashboard reads (Dashboard::CommitProgress) restarts at the player's last
  #   "I've committed" press (CommitSkip) or at their last ship (a commit found on GitHub restarts it too). So the key changes only when one of those happens.
  #
  # The ship message is no longer decided here: its steps come from the hours since the last ship (Dms::Pacing::ShipLadder).
  #
  # Buttons: the commit DM's button opens the dashboard with the commit pop-up already open (/dashboard?commit=1); the ship DM's opens the ship form.
  # Both are link buttons, sent as tracked /m/:token links by the engine.
  module CommitShipReminder
    COMMIT_KEY = "commit_reminder".freeze
    SHIP_KEY = "ship_reminder_dm".freeze

    module_function

    # The commit candidate for a player (a Dms::Pacing::Candidate), or nil. `state` is a Dms::Pacing::State.
    def commit_candidate(state)
      project = state.project
      return nil unless project
      return nil if unseen_in_redesign?(state.user, project)

      result = state.next_step
      return nil unless result.certain? && result.uncommitted_seconds.positive?
      return nil if result.uncommitted_seconds < state.config.commit_seconds

      tracked = automatic_commit_tracking?(state.user, project, state.now)
      return nil if tracked && result.uncommitted_seconds < state.config.commit_seconds_tracked

      last_ship = state.last_ship_id
      subject = "commit:#{project.id}:#{last_ship}:#{commit_boundary(state.user, project)}"
      Pacing::Candidate.build(key: COMMIT_KEY, lane: "comfort", need: :commit, subject_key: subject, vars: vars(state.user, project, result), buttons_vars: links(project),
                              meta: { "uncommitted_seconds" => result.uncommitted_seconds })
    end

    # True for a player on the redesigned dashboard (flag `dashboard_v2`) whose commits can never be found (opted out of GitHub, or the project's git link is on another
    # host). That page has no "I've committed" button, so the commit DM's button would land on a pop-up with nothing to press and its boundary could never move.
    def unseen_in_redesign?(user, project)
      return false unless Features.enabled?(:dashboard_v2, user)

      link = project.repo_url
      user.github_opted_out? || (link.present? && !Projects::RepoUrl.github?(link))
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

    # When the player last pressed "I've committed" on the project (epoch seconds), 0 when never. The only commit time a commit DM can key on: a player whose
    # commits are found on GitHub never gets this DM (see automatic_commit_tracking?).
    def commit_boundary(user, project)
      CommitSkip.last_at(user_id: user.id, project_id: project.id)&.to_i.to_i
    end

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

    def links(project)
      { commit_url: Notifications::Links.dashboard_commit, dashboard_url: Notifications::Links.dashboard, ship_url: Notifications::Links.ship_form(project.id) }
    end
  end
end
