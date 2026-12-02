# The seconds shipped by everybody in one calendar week (Friday to Thursday, UTC), frozen the first time anything needs it
# (Bosses::WeekActivity). The boss multiplier reads the PREVIOUS week's figure, and approvals that lower hours or withdrawals after the week
# must not give two ships of the same week different multipliers, so the number is written once and never recomputed. An aggregate over
# all players: no user, no name.
class WeekActivity < ApplicationRecord
  self.primary_key = :week_starts_on

  validates :week_starts_on, presence: true
  validates :shipped_seconds, numericality: { only_integer: true, greater_than_or_equal_to: 0 }
  validate :a_friday

  private

  def a_friday
    errors.add(:week_starts_on, "must be a Friday") if week_starts_on && week_starts_on.wday != Game::Weeks::START_WDAY
  end
end
