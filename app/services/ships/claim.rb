module Ships
  # The review queue's soft lock (after Save Point's review claims): the staff member who has a waiting ship open (`ships.claimed_by_id`,
  # `claimed_at`), so two reviewers do not review the same ship. A claim is live for TTL after it was taken or refreshed (opening the ship again
  # refreshes it) and then lapses by itself; anyone may take over a live claim on purpose. A reviewer holds one claim at a time: taking a ship lets go
  # of the others. Deciding a ship lets go of it (`release`). Never on the reviewer's own ship, and only on a waiting ship.
  #
  # It is advisory: it changes nothing about the ship, the teen, hours or coins. Ships::Approve and Ships::Reject still decide under the ship's row
  # lock, so even two decisions at once can never both happen. Every write here is ONE conditional UPDATE, so two reviewers asking for the same ship
  # at the same moment cannot both get it.
  module Claim
    TTL = 15.minutes
    # Ships skipped in this browser session (Admin::ShipsController keeps the ids); bounded so the session cookie stays small.
    SKIP_LIMIT = 100

    module_function

    def live?(ship, now: Time.current) = ship.status_submitted? && ship.claimed_by_id.present? && ship.claimed_at.present? && ship.claimed_at > now - TTL

    # A live claim held by someone other than `reviewer`: the page shows "being reviewed by" and offers to take over.
    def held_by_other?(ship, reviewer, now: Time.current) = live?(ship, now: now) && ship.claimed_by_id != reviewer.id

    # When the live claim lapses (nil when there is none).
    def expires_at(ship, now: Time.current) = (ship.claimed_at + TTL if live?(ship, now: now))

    # Takes (or refreshes) the claim on `ship` for `reviewer` when it is free, lapsed or already theirs; `force` takes it over from someone else.
    # Returns true when the reviewer holds it afterwards. The ship's attributes are updated to what the database now says.
    def acquire(ship, reviewer, force: false, now: Time.current)
      return false unless ship.user_id != reviewer.id

      scope = Ship.waiting.where(id: ship.id)
      scope = claimable(scope, reviewer, now) unless force
      taken = scope.update_all(claimed_by_id: reviewer.id, claimed_at: now) == 1
      release_others(reviewer, keep: ship.id) if taken
      ship.claimed_by_id, ship.claimed_at = Ship.where(id: ship.id).pick(:claimed_by_id, :claimed_at)
      ship.association(:claimed_by).reset
      taken
    end

    # Claims and returns the oldest waiting ship `reviewer` can take (not their own, not held by someone else, not in `skip`), or nil. The row is
    # picked with FOR UPDATE SKIP LOCKED, so two reviewers asking at once get two different ships.
    def next_for(reviewer, skip: [], now: Time.current)
      candidates = claimable(Ship.waiting.where.not(user_id: reviewer.id), reviewer, now)
      candidates = candidates.where.not(id: skip) if skip.any?
      id = Ship.transaction do
        picked = candidates.order(:submitted_at, :id).lock("FOR UPDATE SKIP LOCKED").limit(1).pick(:id)
        picked if picked && Ship.where(id: picked).update_all(claimed_by_id: reviewer.id, claimed_at: now) == 1
      end
      return unless id

      release_others(reviewer, keep: id)
      Ship.find(id)
    end

    # Lets go of a ship (a decision was made, or the reviewer skipped it). `reviewer` limits it to their own claim.
    def release(ship, reviewer: nil)
      scope = Ship.where(id: ship.id)
      scope = scope.where(claimed_by_id: reviewer.id) if reviewer
      scope.update_all(claimed_by_id: nil, claimed_at: nil)
    end

    # What stops `reviewer` from getting a next ship: counts of waiting ships held by others, skipped, and their own (for the empty-queue message).
    def blocked_counts(reviewer, skip: [], now: Time.current)
      waiting = Ship.waiting
      {
        waiting: waiting.count,
        held: waiting.where.not(claimed_by_id: [ nil, reviewer.id ]).where("claimed_at > ?", now - TTL).count,
        skipped: skip.any? ? waiting.where(id: skip).count : 0,
        own: waiting.where(user_id: reviewer.id).count
      }
    end

    def claimable(scope, reviewer, now)
      scope.where("ships.claimed_by_id IS NULL OR ships.claimed_by_id = :me OR ships.claimed_at IS NULL OR ships.claimed_at <= :cutoff",
                  me: reviewer.id, cutoff: now - TTL)
    end

    def release_others(reviewer, keep:)
      Ship.where(claimed_by_id: reviewer.id).where.not(id: keep).update_all(claimed_by_id: nil, claimed_at: nil)
    end
  end
end
