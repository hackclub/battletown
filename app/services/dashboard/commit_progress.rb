module Dashboard
  # What the commit step needs to know, nothing more: whether commit checking is on at all (a game with no GitHub app never asks for a commit) and the
  # UNCOMMITTED TIME, in seconds: the coding on the active project since the player's last commit found on GitHub or their last "I've committed" press, or since
  # their last ship if that is later. Time of THRESHOLD seconds or less counts as nothing (a few minutes of coding is not worth a commit), so this is
  # either 0 or more than THRESHOLD.
  #
  # `known` is false when GitHub could not be asked (a timeout, a rate limit, an outage): the uncommitted time is then 0 only because nothing is known, not
  # because the player committed. The dashboard treats it as 0 (the commit step is not due until GitHub answers); a job that messages someone must not act on it.
  class CommitProgress < Data.define(:enabled, :uncommitted_seconds, :known)
    THRESHOLD = 10 * 60

    # How far back the last commit is looked for (a commit older than this is as good as none: the last "I've committed" press or the ship's own window decides).
    LOOKBACK = 30.days

    def initialize(enabled:, uncommitted_seconds:, known: true) = super

    # Settles a raw number of seconds into the figure above.
    def self.settle(seconds) = seconds > THRESHOLD ? seconds : 0

    def self.off = new(enabled: false, uncommitted_seconds: 0)

    # The uncommitted time on `project` (the player's active project) as of `now`. `window_seconds` is the project's coding since its last ship, which the caller has
    # already read. GitHub is only asked when the time since the last "I've committed" press alone is already over the threshold (below it nothing can be due), and
    # not at all when no GitHub app is set up. One call to Github::Commits.since at most (cached for a minute per player, repository and minute).
    def self.load(user:, project:, window_seconds:, now: Time.current, fresh: false, quick: true)
      return off unless Github::Config.enabled?
      return new(enabled: true, uncommitted_seconds: 0) unless project

      skipped_at = CommitSkip.last_at(user_id: user.id, project_id: project.id)
      # With no "I've committed" press the clock runs from the start of the ship window, which the caller has already read: no second pass over the ledger.
      raw = skipped_at ? Ships::Window.seconds_after(project, skipped_at) : window_seconds
      return new(enabled: true, uncommitted_seconds: 0) unless raw > THRESHOLD

      lookup = Github::Commits.since(user: user, project: project, from: now - LOOKBACK, fresh: fresh, quick: quick)
      # GitHub could not be asked: that is not "no commit", so it must not count as uncommitted time. The step is not due until it answers.
      return new(enabled: true, uncommitted_seconds: 0, known: false) if lookup.status == :error

      committed_at = lookup.commits.first&.dig(:at)
      since = [ skipped_at, (Time.zone.at(committed_at) if committed_at) ].compact.max
      seconds = since == skipped_at ? raw : Ships::Window.seconds_after(project, since)
      new(enabled: true, uncommitted_seconds: settle(seconds))
    end

    def uncommitted? = uncommitted_seconds.positive?
  end
end
