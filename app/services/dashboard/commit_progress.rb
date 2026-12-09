module Dashboard
  # What the commit step needs to know, nothing more: whether commit checking is on at all (a game with no GitHub app never asks for a commit) and the
  # UNCOMMITTED TIME, in seconds: the coding on the active project since the player's last commit found on GitHub or their last "I've committed" press, or since
  # their last ship if that is later. Time of THRESHOLD seconds or less counts as nothing (a few minutes of coding is not worth a commit), so this is
  # either 0 or more than THRESHOLD.
  class CommitProgress < Data.define(:enabled, :uncommitted_seconds)
    THRESHOLD = 10 * 60

    # Settles a raw number of seconds into the figure above.
    def self.settle(seconds) = seconds > THRESHOLD ? seconds : 0

    def self.off = new(enabled: false, uncommitted_seconds: 0)

    def uncommitted? = uncommitted_seconds.positive?
  end
end
