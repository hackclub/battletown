# What a cutoff (HackatimeNameFloor) did to ONE waiting ship (Ships::DoubleClaimFloor): its numbers before any cutoff, what it holds now, and what happened.
# outcome: recomputed (fewer hours, still waiting), empty (nothing left: the ship stays in the queue with a note and the reviewer's double-claim blocker, which opens the
# page on Reject), unreproducible (the ship's hours could not be recalculated exactly, so it was left as
# it was and the reviewer's own blocker stands). `restored_at` is set when staff undid the cutoff for this ship.
class ShipCutoffChange < ApplicationRecord
  OUTCOMES = %w[recomputed empty unreproducible].freeze

  belongs_to :user
  belongs_to :ship

  validates :outcome, inclusion: { in: OUTCOMES }

  scope :live, -> { where(restored_at: nil) }
end
