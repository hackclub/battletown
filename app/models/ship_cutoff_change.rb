# What a cutoff (HackatimeNameFloor) did to ONE waiting ship (Ships::DoubleClaimFloor): its numbers before any cutoff, what it holds now, and what happened.
# outcome: recomputed (fewer hours, still waiting), returned (nothing left: sent back with the standard to-do), empty_pending (nothing left, waiting for a
# reviewer to return it: DoubleClaimFloor::AUTO_RETURN_WHEN_EMPTY is off), unreproducible (the ship's hours could not be recalculated exactly, so it was left as
# it was and the reviewer's own blocker stands). `restored_at` is set when staff undid the cutoff for this ship.
class ShipCutoffChange < ApplicationRecord
  OUTCOMES = %w[recomputed returned empty_pending unreproducible].freeze

  belongs_to :user
  belongs_to :ship

  validates :outcome, inclusion: { in: OUTCOMES }

  scope :live, -> { where(restored_at: nil) }
end
