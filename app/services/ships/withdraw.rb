module Ships
  # The teen takes their ship back (a draft or a submitted one that is still waiting). Under `ship.with_lock` with the
  # status checked again, so it cannot race a reviewer's decision: whichever gets the lock first wins. A withdrawn
  # ship gives its window back, so the same hours go into the next ship. It stops counting as damage to its boss
  # (which can only lower it, so there is nothing to re-check). Taking back a SUBMITTED ship emits
  # `ship_withdrawn.battletown` (ship_id only) after the change is saved; throwing away a draft, which was never shipped, emits nothing.
  #
  # ONE HOUR HITS ONE BOSS. A submitted ship whose boss has been DEFEATED cannot be withdrawn (it raises BossDefeated): its hours were part of the
  # damage that brought that boss down, a defeat is final, and giving the window back would let the same hours hit the next boss. The boss is read
  # under the boss chain lock (after the ship's own lock: user, project, ship, chain, as in Ships::Submit), so a withdrawal and the defeat that
  # counts this ship take turns: either the ship is withdrawn first and the defeat does not count it, or the defeat is recorded first and the
  # withdrawal is refused. A draft has no boss and is always free to discard.
  module Withdraw
    # The ship helped to defeat its boss, so its hours count for good.
    class BossDefeated < StandardError
      MESSAGE = "This ship helped defeat a boss, so it counts for good. Ship your next hours as a new ship.".freeze

      def initialize(message = MESSAGE) = super
    end

    module_function

    # true when the ship was withdrawn now; false when it was already decided (approved or rejected) or withdrawn. Raises BossDefeated when its
    # boss has fallen, and Bosses::Chain::Busy when the chain lock was not free in time (nothing is changed in either case).
    def call(ship:)
      withdrawn = false
      was_submitted = false
      ship.with_lock do
        next unless ship.open?

        was_submitted = ship.status_submitted?
        raise BossDefeated if was_submitted && Bosses::Chain.defeated?(ship.boss_id)

        # A draft has no submitted_at, but every non-draft ship must have one (ships_submitted_at_check): discarding a draft stamps it.
        # Such a withdrawn draft has submitted_at and no boss. Release 2's precondition looks only at submitted or approved ships (plan 9.4), so it never trips on one.
        #
        # A discarded draft was never shipped, so what is in it does not have to be valid to throw it away: an unfinished draft (no description, no
        # repository link) fails the checks that only exempt a DRAFT, and would otherwise raise here, which also broke rejecting a project that had one
        # (Ships::Reject.withdraw_others). A draft is therefore saved without the content validations. A submitted ship, which had to pass them, keeps them.
        ship.assign_attributes(status: "withdrawn", submitted_at: ship.submitted_at || Time.current)
        was_submitted ? ship.save! : ship.save!(validate: false)
        withdrawn = true
      end
      ActiveSupport::Notifications.instrument("ship_withdrawn.battletown", ship_id: ship.id) if withdrawn && was_submitted
      withdrawn
    end
  end
end
