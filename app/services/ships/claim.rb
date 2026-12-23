module Ships
  # The review queue's soft lock (after Save Point's review claims): the staff member who is reviewing a waiting ship (`ships.claimed_by_id`,
  # `claimed_at`), so two reviewers do not review the same ship. A claim is taken on purpose, never by looking: "Review next" (and the next ship
  # after a decision) claims the ship it opens, and "Start review" on a ship page claims that ship. It is live for TTL after it was taken or
  # renewed and then lapses by itself; anyone may take over a live claim on purpose. A reviewer may hold several (a second tab never drops the
  # first); "Review next" never hands a reviewer a ship they already hold. Deciding a ship lets go of it (`release`). Never on the reviewer's own
  # ship, and only on a waiting ship.
  #
  # It is advisory: it changes nothing about the ship, the teen, hours or coins. Ships::Approve and Ships::Reject still decide under the ship's row
  # lock, so even two decisions at once can never both happen. Every write here is ONE conditional UPDATE, so two reviewers asking for the same ship
  # at the same moment cannot both get it.
  module Claim
    TTL = 15.minutes
    # Ships skipped in this browser session (Admin::ShipsController keeps the ids); bounded so the session cookie stays small.
    SKIP_LIMIT = 100
    # Nobody holds it, or the claim has lapsed (bind :cutoff to now - TTL).
    FREE_OR_LAPSED = "ships.claimed_by_id IS NULL OR ships.claimed_at IS NULL OR ships.claimed_at <= :cutoff".freeze

    module_function

    def live?(ship, now: Time.current) = ship.status_submitted? && ship.claimed_by_id.present? && ship.claimed_at.present? && ship.claimed_at > now - TTL

    # A live claim held by someone other than `reviewer`: the page shows "being reviewed by" and offers to take over.
    def held_by_other?(ship, reviewer, now: Time.current) = live?(ship, now: now) && ship.claimed_by_id != reviewer.id

    # A live claim held by `reviewer`.
    def held_by?(ship, reviewer, now: Time.current) = live?(ship, now: now) && ship.claimed_by_id == reviewer.id

    # When the live claim lapses (nil when there is none).
    def expires_at(ship, now: Time.current) = (ship.claimed_at + TTL if live?(ship, now: now))

    # Takes (or renews) the claim on `ship` for `reviewer` when it is free, lapsed or already theirs; `force` takes it over from someone else.
    # Returns true when the reviewer holds it afterwards. The ship's attributes are updated to what the database now says. Other claims the
    # reviewer holds are left alone.
    def acquire(ship, reviewer, force: false, now: Time.current)
      return false unless ship.user_id != reviewer.id

      scope = Ship.waiting.where(id: ship.id)
      scope = scope.where("#{FREE_OR_LAPSED} OR ships.claimed_by_id = :me", cutoff: now - TTL, me: reviewer.id) unless force
      taken = scope.update_all(claimed_by_id: reviewer.id, claimed_at: now) == 1
      # Mirror the row without leaving unsaved changes behind (the decision that may follow locks the ship, which refuses a dirty record).
      ship.claimed_by_id, ship.claimed_at = Ship.where(id: ship.id).pick(:claimed_by_id, :claimed_at)
      ship.clear_attribute_changes(%i[claimed_by_id claimed_at])
      ship.association(:claimed_by).reset
      taken
    end

    # Claims and returns the oldest waiting ship nobody holds (not the reviewer's own, not one they already hold, not in `skip`), or nil. The row
    # is picked with FOR UPDATE SKIP LOCKED, so two reviewers asking at once get two different ships.
    def next_for(reviewer, skip: [], now: Time.current)
      candidates = Ship.waiting.where.not(user_id: reviewer.id).where(FREE_OR_LAPSED, cutoff: now - TTL)
      candidates = candidates.where.not(id: skip) if skip.any?
      id = Ship.transaction do
        picked = candidates.order(:submitted_at, :id).lock("FOR UPDATE SKIP LOCKED").limit(1).pick(:id)
        picked if picked && Ship.where(id: picked).update_all(claimed_by_id: reviewer.id, claimed_at: now) == 1
      end
      Ship.find(id) if id
    end

    # Lets go of a ship (a decision was made, or the reviewer skipped it). `reviewer` limits it to their own claim.
    def release(ship, reviewer: nil)
      scope = Ship.where(id: ship.id)
      scope = scope.where(claimed_by_id: reviewer.id) if reviewer
      scope.update_all(claimed_by_id: nil, claimed_at: nil)
    end

    # Why `reviewer` gets no next ship, for the empty-queue message. Every waiting ship lands in exactly one reason, first match wins (being
    # reviewed by someone else, already open by you, skipped by you, your own), so the parts add up to `waiting` whenever next_for finds nothing.
    def blocked_counts(reviewer, skip: [], now: Time.current)
      live = "ships.claimed_by_id IS NOT NULL AND ships.claimed_at > :cutoff"
      skipped = skip.any? ? "ships.id IN (:skip)" : "FALSE"
      sql = [
        "COUNT(*)",
        "COUNT(*) FILTER (WHERE #{live} AND ships.claimed_by_id <> :me)",
        "COUNT(*) FILTER (WHERE #{live} AND ships.claimed_by_id = :me)",
        "COUNT(*) FILTER (WHERE NOT (#{live}) AND #{skipped})",
        "COUNT(*) FILTER (WHERE NOT (#{live}) AND NOT (#{skipped}) AND ships.user_id = :me)"
      ].map { |part| Arel.sql(Ship.sanitize_sql_array([ part, { cutoff: now - TTL, me: reviewer.id, skip: skip } ])) }
      %i[waiting held mine skipped own].zip(Ship.waiting.pick(*sql)).to_h
    end
  end
end
